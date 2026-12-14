import Foundation

/// One pull request or issue, as a GitHub list row shows it. `id` is
/// GitHub's node id; `repository` and `number` name it for gh.
package struct GitHubItem: Codable, Sendable, Equatable, Hashable, Identifiable {
    package enum Kind: String, Codable, Sendable {
        case pullRequest
        case issue
    }

    package enum State: String, Codable, Sendable {
        case open
        case draft
        case merged
        case closed
    }

    /// Why a closed issue was closed, as GitHub says it.
    package enum ClosedReason: String, Codable, Sendable {
        case completed
        /// Not planned, or a duplicate.
        case notPlanned
    }

    package let id: String
    package let kind: Kind
    /// `owner/name`.
    package let repository: String
    package let number: Int
    package var title: String
    package var url: String
    package var author: String?
    package var state: State
    package var updatedAt: Date
    package var commentCount: Int
    /// A pull request's checks on its last commit; nil for an issue.
    package var checks: GitHubChecks?
    package var review: GitHubReviewDecision?
    package var additions: Int?
    package var deletions: Int?
    package var labels: [GitHubLabel]
    /// A closed issue's reason; nil for anything else, and when GitHub or a
    /// list saved before Heeler read it gave none.
    package var closedReason: ClosedReason? = nil
    /// Who it is assigned to, as the list read them; nil where a read did
    /// not ask, as a pull request's detail does not.
    package var assignees: [String]? = nil
    /// Whether an organization owns the repository, which GitHub's search
    /// names with `org:` rather than `user:`; nil where a read did not ask.
    package var ownerIsOrganization: Bool? = nil
    /// A GitHub App's bot opened it, which no person filter can name; nil
    /// where a read did not ask.
    package var authorIsApp: Bool? = nil
    /// A pull request asks the account for its review, of it or of a team
    /// it is in; nil for an issue and where a read did not ask.
    package var asksViewerToReview: Bool? = nil

    /// The repository's name without its owner.
    package var repositoryName: String {
        repository.split(separator: "/").last.map(String.init) ?? repository
    }

    /// The login that owns the repository.
    package var repositoryOwner: String {
        repository.split(separator: "/").first.map(String.init) ?? repository
    }

    /// This item as another read found it, keeping what only the list read
    /// asks for where that read did not.
    package func updated(to newer: GitHubItem) -> GitHubItem {
        var item = newer
        item.assignees = newer.assignees ?? assignees
        item.ownerIsOrganization = newer.ownerIsOrganization ?? ownerIsOrganization
        item.authorIsApp = newer.authorIsApp ?? authorIsApp
        item.asksViewerToReview = newer.asksViewerToReview ?? asksViewerToReview
        return item
    }

    package init(id: String, kind: Kind, repository: String, number: Int, title: String, url: String, author: String? = nil, state: State, updatedAt: Date, commentCount: Int, checks: GitHubChecks? = nil, review: GitHubReviewDecision? = nil, additions: Int? = nil, deletions: Int? = nil, labels: [GitHubLabel], closedReason: ClosedReason? = nil, assignees: [String]? = nil, ownerIsOrganization: Bool? = nil, authorIsApp: Bool? = nil, asksViewerToReview: Bool? = nil) {
        self.id = id
        self.kind = kind
        self.repository = repository
        self.number = number
        self.title = title
        self.url = url
        self.author = author
        self.state = state
        self.updatedAt = updatedAt
        self.commentCount = commentCount
        self.checks = checks
        self.review = review
        self.additions = additions
        self.deletions = deletions
        self.labels = labels
        self.closedReason = closedReason
        self.assignees = assignees
        self.ownerIsOrganization = ownerIsOrganization
        self.authorIsApp = authorIsApp
        self.asksViewerToReview = asksViewerToReview
    }
}

/// How a pull request's checks stand, by count.
package struct GitHubChecks: Codable, Sendable, Equatable, Hashable {
    package var failing: Int
    package var pending: Int
    package var passing: Int

    package enum Summary: Equatable {
        case failing(Int)
        case running
        case passing
        case none
    }

    package var summary: Summary {
        if failing > 0 { return .failing(failing) }
        if pending > 0 { return .running }
        if passing > 0 { return .passing }
        return .none
    }

    package init(failing: Int, pending: Int, passing: Int) {
        self.failing = failing
        self.pending = pending
        self.passing = passing
    }
}

package enum GitHubReviewDecision: String, Codable, Sendable {
    case approved
    case changesRequested
    case reviewRequired
}

package struct GitHubLabel: Codable, Sendable, Equatable, Hashable {
    package let name: String
    /// Six hex digits, as GitHub gives it.
    package let color: String

    package init(name: String, color: String) {
        self.name = name
        self.color = color
    }
}

/// One page of one GitHub search, newest first.
package struct GitHubSearchPage: Sendable, Equatable {
    /// GitHub's count of everything the search matches.
    package let totalCount: Int
    /// Where the next page starts.
    package let endCursor: String?
    package let hasNextPage: Bool
    package let items: [GitHubItem]

    package init(totalCount: Int, endCursor: String?, hasNextPage: Bool, items: [GitHubItem]) {
        self.totalCount = totalCount
        self.endCursor = endCursor
        self.hasNextPage = hasNextPage
        self.items = items
    }
}

/// A segment's list as GitHub's searches answered it, read a page at a time
/// (ADR 0065): the items shown, newest first, and what each search holds
/// beyond them. With two searches, which never share an item, the list
/// shows the newest of both, so an item waits until every search that could
/// hold a newer one has been read that far.
package struct GitHubItemList: Codable, Sendable, Equatable {
    package struct Search: Codable, Sendable, Equatable {
        /// GitHub's search query, which reads its later pages.
        package let query: String
        package var totalCount: Int
        package var endCursor: String?
        package var hasNextPage: Bool
        /// Read and not shown yet, newest first.
        package var waiting: [GitHubItem]

        package init(query: String, totalCount: Int, endCursor: String? = nil, hasNextPage: Bool, waiting: [GitHubItem]) {
            self.query = query
            self.totalCount = totalCount
            self.endCursor = endCursor
            self.hasNextPage = hasNextPage
            self.waiting = waiting
        }
    }

    /// Which list a later page belongs to: a read of the first pages makes
    /// a new one.
    package let id: UUID
    package private(set) var items: [GitHubItem]
    package private(set) var searches: [Search]

    /// The first page of each search, `count` items shown.
    package init(firstPages: [(query: String, page: GitHubSearchPage)], showing count: Int = GitHubListRead.pageSize) {
        id = UUID()
        items = []
        searches = firstPages.map { query, page in
            Search(
                query: query, totalCount: page.totalCount, endCursor: page.endCursor,
                hasNextPage: page.hasNextPage, waiting: [])
        }
        for (index, entry) in firstPages.enumerated() { add(entry.page.items, to: index) }
        show(count)
    }

    /// GitHub's count across the searches, never less than what is shown.
    package var totalCount: Int {
        max(items.count, searches.reduce(0) { $0 + $1.totalCount })
    }

    /// Something is left to show, read or not.
    package var hasMore: Bool {
        searches.contains { !$0.waiting.isEmpty || $0.hasNextPage }
    }

    /// The searches whose next page must be read before `count` more items
    /// can be shown in order.
    package func searchesToRead(for count: Int = GitHubListRead.pageSize) -> [Int] {
        searches.indices.filter { searches[$0].hasNextPage && searches[$0].waiting.count < count }
    }

    /// Takes in the next page of the search at `index`.
    package mutating func add(_ page: GitHubSearchPage, to index: Int) {
        guard searches.indices.contains(index) else { return }
        searches[index].totalCount = page.totalCount
        searches[index].endCursor = page.endCursor
        searches[index].hasNextPage = page.hasNextPage
        add(page.items, to: index)
    }

    /// Shows up to `count` more items, newest first, stopping where a
    /// search that has run out of read items has more on GitHub.
    package mutating func show(_ count: Int = GitHubListRead.pageSize) {
        var shown = 0
        while shown < count {
            if searches.contains(where: { $0.waiting.isEmpty && $0.hasNextPage }) { return }
            var newest: Int?
            for index in searches.indices {
                guard let head = searches[index].waiting.first else { continue }
                if let current = newest, let best = searches[current].waiting.first,
                    head.updatedAt <= best.updatedAt
                {
                    continue
                }
                newest = index
            }
            guard let newest else { return }
            let item = searches[newest].waiting.removeFirst()
            // An item updated between two pages can come back on the later one.
            guard !items.contains(where: { $0.id == item.id }) else { continue }
            items.append(item)
            shown += 1
        }
    }

    /// Replaces every copy of an item that was read again.
    package mutating func replace(_ item: GitHubItem) {
        for index in items.indices where items[index].id == item.id {
            items[index] = items[index].updated(to: item)
        }
        for search in searches.indices {
            for index in searches[search].waiting.indices where searches[search].waiting[index].id == item.id {
                searches[search].waiting[index] = searches[search].waiting[index].updated(to: item)
            }
        }
    }

    private mutating func add(_ items: [GitHubItem], to index: Int) {
        let known = Set(self.items.map(\.id)).union(searches[index].waiting.map(\.id))
        searches[index].waiting += items.filter { !known.contains($0.id) }
    }
}

/// One read of the lists on one Host at the filters' defaults: what
/// involves the account gh is signed in to there. The device keeps it.
package struct GitHubList: Codable, Sendable, Equatable {
    package let login: String
    package var pullRequests: GitHubItemList
    package var issues: GitHubItemList
    package let readAt: Date

    package subscript(kind: GitHubItem.Kind) -> GitHubItemList {
        get {
            switch kind {
            case .pullRequest: pullRequests
            case .issue: issues
            }
        }
        set {
            switch kind {
            case .pullRequest: pullRequests = newValue
            case .issue: issues = newValue
            }
        }
    }

    /// Replaces every copy of an item that was read again.
    package mutating func replace(_ item: GitHubItem) {
        pullRequests.replace(item)
        issues.replace(item)
    }

    package init(login: String, pullRequests: GitHubItemList, issues: GitHubItemList, readAt: Date) {
        self.login = login
        self.pullRequests = pullRequests
        self.issues = issues
        self.readAt = readAt
    }
}

/// What a pull request's or an issue's detail shows beyond its list row: a
/// second read of the one item, made when the detail opens and kept in
/// memory only.
package struct GitHubItemDetail: Sendable, Equatable {
    /// The row as this read found it, which replaces the list's copy.
    package let item: GitHubItem
    /// The account gh is signed in to, which "You" stands for.
    package let viewer: String
    /// Markdown, as its author wrote it.
    package let body: String
    /// The pictures and videos GitHub shows in the body, in reading order,
    /// at the addresses this read gave (`GitHubMedia`).
    package let media: [GitHubMedia]
    /// Nil for an issue.
    package let pullRequest: GitHubPullRequestDetail?
    /// Who an issue is assigned to; empty for a pull request.
    package let assignees: [String]
    /// The repository's default branch, which a worktree for an issue
    /// starts from; nil for an empty repository.
    package let defaultBranch: String?
    package let readAt: Date
    package var comments: [GitHubComment] = []
    package var hasEarlierComments = false
    /// The pull requests that reference or connect to an issue, in the
    /// order `GitHubLinkedPullRequest.ordered` gives; empty for a pull request.
    package var linkedPullRequests: [GitHubLinkedPullRequest] = []

    /// What the account may have missed among the comments read: the ones
    /// that tag it and the ones a maintainer wrote, newest first.
    package func commentsForViewer(limit: Int = 3) -> [GitHubComment] {
        comments.filter { $0.hiddenReason == nil && $0.author != viewer && ($0.isMaintainer || $0.mentions(viewer)) }
            .sorted { $0.createdAt > $1.createdAt }
            .prefix(limit).map { $0 }
    }

    /// The account opened it.
    package var isViewers: Bool {
        pullRequest?.isViewers ?? (item.author == viewer)
    }

    package var allMedia: [GitHubMedia] {
        media + comments.flatMap(\.media)
    }
}

package struct GitHubComment: Sendable, Equatable, Identifiable {
    package enum HiddenReason: Sendable, Equatable {
        case outdated
        case resolved
        case offTopic
        case duplicate
        case other

        package init(gitHub reason: String?) {
            switch reason?.lowercased().replacingOccurrences(of: "_", with: "-") {
            case "outdated": self = .outdated
            case "resolved": self = .resolved
            case "off-topic": self = .offTopic
            case "duplicate": self = .duplicate
            default: self = .other
            }
        }
    }

    package let id: String
    package let author: String?
    package let authorIsApp: Bool
    /// The repository's owner, a member of its organization or a
    /// collaborator wrote it.
    package let isMaintainer: Bool
    package let createdAt: Date
    package let body: String
    package let media: [GitHubMedia]
    package let hiddenReason: HiddenReason?

    package init(id: String, author: String?, authorIsApp: Bool, isMaintainer: Bool = false, createdAt: Date, body: String, media: [GitHubMedia], hiddenReason: HiddenReason?) {
        self.id = id
        self.author = author
        self.authorIsApp = authorIsApp
        self.isMaintainer = isMaintainer
        self.createdAt = createdAt
        self.body = body
        self.media = media
        self.hiddenReason = hiddenReason
    }
}

extension GitHubComment {
    /// The body tags `login` as `@login`, whatever the case, and not as the
    /// start of a longer name.
    package func mentions(_ login: String) -> Bool {
        guard !login.isEmpty else { return false }
        let name = Array(login.lowercased()), text = Array(body.lowercased())
        func isLoginCharacter(_ c: Character) -> Bool { c.isLetter || c.isNumber || c == "-" }
        for i in text.indices where text[i] == "@" {
            let end = i + 1 + name.count
            guard end <= text.count, Array(text[(i + 1)..<end]) == name else { continue }
            let before = i == 0 || !isLoginCharacter(text[i - 1])
            let after = end == text.count || !isLoginCharacter(text[end])
            if before, after { return true }
        }
        return false
    }
}

/// A pull request that references or connects to an issue, as its row shows.
package struct GitHubLinkedPullRequest: Sendable, Equatable, Identifiable {
    package let item: GitHubItem
    /// GitHub says merging it closes the issue, or it is connected to it.
    package let closes: Bool
    package var id: String { item.id }

    package init(item: GitHubItem, closes: Bool) {
        self.item = item
        self.closes = closes
    }

    /// Open (and draft) before merged before closed, the newest change first.
    package static func ordered(_ pulls: [GitHubLinkedPullRequest]) -> [GitHubLinkedPullRequest] {
        func rank(_ state: GitHubItem.State) -> Int {
            switch state {
            case .open, .draft: 0
            case .merged: 1
            case .closed: 2
            }
        }
        return pulls.sorted {
            let (a, b) = (rank($0.item.state), rank($1.item.state))
            return a != b ? a < b : $0.item.updatedAt > $1.item.updatedAt
        }
    }
}

package struct GitHubPullRequestDetail: Sendable, Equatable {
    package let headBranch: String
    package let baseBranch: String
    package let changedFiles: Int
    package let isViewers: Bool
    /// The head branch is in a fork, owned by `headOwner`.
    package let isCrossRepository: Bool
    package let headOwner: String?
    package let review: GitHubReviewState
    /// GitHub's `mergeable` (MERGEABLE, CONFLICTING, UNKNOWN), for merging.
    package let mergeable: String?
    /// GitHub's `mergeStateStatus` (CLEAN, BLOCKED, BEHIND, DIRTY, ...).
    package let mergeState: String?
    /// The head commit's id. A merge names it, so a commit pushed after the
    /// user looked is not merged with it.
    package let headCommit: String?
    /// The head branch is still on GitHub.
    package let headBranchExists: Bool
    /// Who merged it, once merged.
    package let mergedBy: String?
    /// How many parents its merge commit has, once merged: two for a merge
    /// commit, one for a squash or a rebase.
    package let mergeCommitParents: Int?
    package let mergeSettings: GitHubMergeSettings

    package init(headBranch: String, baseBranch: String, changedFiles: Int, isViewers: Bool, isCrossRepository: Bool, headOwner: String?, review: GitHubReviewState, mergeable: String?, mergeState: String?, headCommit: String?, headBranchExists: Bool, mergedBy: String?, mergeCommitParents: Int?, mergeSettings: GitHubMergeSettings) {
        self.headBranch = headBranch
        self.baseBranch = baseBranch
        self.changedFiles = changedFiles
        self.isViewers = isViewers
        self.isCrossRepository = isCrossRepository
        self.headOwner = headOwner
        self.review = review
        self.mergeable = mergeable
        self.mergeState = mergeState
        self.headCommit = headCommit
        self.headBranchExists = headBranchExists
        self.mergedBy = mergedBy
        self.mergeCommitParents = mergeCommitParents
        self.mergeSettings = mergeSettings
    }
}

/// How a pull request's repository lets it be merged.
package struct GitHubMergeSettings: Sendable, Equatable {
    /// The methods the repository allows, in the order the sheet lists them.
    package let allowed: [GitHubMergeMethod]
    /// GitHub's choice for the account in this repository: the method it
    /// last used there, or the repository's default.
    package let preferred: GitHubMergeMethod?
    /// GitHub deletes a merged pull request's branch itself.
    package let deletesBranch: Bool

    /// The method the sheet starts on.
    package var initial: GitHubMergeMethod? {
        preferred.flatMap { allowed.contains($0) ? $0 : nil } ?? allowed.first
    }

    package init(allowed: [GitHubMergeMethod], preferred: GitHubMergeMethod?, deletesBranch: Bool) {
        self.allowed = allowed
        self.preferred = preferred
        self.deletesBranch = deletesBranch
    }
}

package enum GitHubMergeMethod: String, CaseIterable, Sendable, Identifiable {
    case squash
    case merge
    case rebase

    package var id: Self { self }

    /// GitHub's `PullRequestMergeMethod`.
    package init?(graphQL value: String) {
        switch value {
        case "SQUASH": self = .squash
        case "MERGE": self = .merge
        case "REBASE": self = .rebase
        default: return nil
        }
    }

    /// gh's flag for it.
    package var flag: String {
        switch self {
        case .squash: "--squash"
        case .merge: "--merge"
        case .rebase: "--rebase"
        }
    }

    package var title: String {
        switch self {
        case .squash: String(localized: "Squash and Merge")
        case .merge: String(localized: "Create a Merge Commit")
        case .rebase: String(localized: "Rebase and Merge")
        }
    }
}

/// Where a pull request's review stands, and with whom.
package enum GitHubReviewState: Sendable, Equatable {
    /// The account's review is asked for, of it or of a team it is in.
    case requestedOfViewer
    case changesRequested(by: [String])
    case approved(by: [String])
    /// Asked of someone else, who has not answered yet.
    case requested(of: [String])
    case notRequested
}

/// Why a Host's lists could not be read.
package enum GitHubReadFailure: Error, Sendable, Equatable {
    /// gh is not on the Host's PATH. `isMac` picks the install command.
    case notInstalled(isMac: Bool)
    /// gh has no usable token on the Host, in the exec and, on a Mac, in the
    /// desktop session too.
    case notSignedIn
    /// GitHub refused for a rate limit; nil when it said no end.
    case rateLimited(retryAt: Date?)
    /// No Server of the Host is connected.
    case offline
    /// The Host cannot run gh this way, such as native Windows.
    case unsupported
    /// The read did not finish in its time.
    case timedOut
    /// gh's own words, or a sentence of Heeler's when it gave none.
    case failed(String)
}
