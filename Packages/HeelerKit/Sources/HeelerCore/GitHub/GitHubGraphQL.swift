import Foundation

/// What every `gh api graphql -i` read shares (ADR 0065): the fields a list
/// row needs, the decoding of GitHub's answer, and how a failed run reads.
package enum GitHubGraphQL {
    /// A pull request's fields as a list row shows them, and its labels,
    /// which the Label filter offers.
    package static let pullRequestFragment = """
        fragment pullRequest on PullRequest {
          id number title url isDraft state updatedAt additions deletions reviewDecision
          author { login } repository { nameWithOwner } comments { totalCount }
          labels(first: 10) { nodes { name color } }
          commits(last: 1) { nodes { commit { statusCheckRollup { contexts(first: 1) {
            checkRunCountsByState { state count } statusContextCountsByState { state count }
          } } } } }
        }
        """

    /// An issue's fields as a list row shows them.
    package static let issueFragment = """
        fragment issue on Issue {
          id number title url state stateReason updatedAt
          author { login } repository { nameWithOwner } comments { totalCount }
          labels(first: 10) { nodes { name color } }
        }
        """

    /// What the list's filters need of a pull request beyond its row's
    /// fields: who it is assigned to, whether a person or an app opened it,
    /// whether an organization owns its repository, and whether it asks the
    /// account for a review. Aliased, so a query that also selects
    /// `reviewRequests` with other arguments stays valid.
    package static let listPullRequestFragment = """
        fragment listPullRequest on PullRequest {
          author { __typename } repository { owner { __typename } } assignees(first: 10) { nodes { login } }
          askedReviewers: reviewRequests(first: 20) { nodes { requestedReviewer { ...listReviewer } } }
          viewerAsk: viewerLatestReviewRequest { requestedReviewer { ...listReviewer } }
        }
        fragment listReviewer on RequestedReviewer {
          __typename ... on User { login } ... on Team { name } ... on Bot { login } ... on Mannequin { login }
        }
        """

    /// What the list's filters need of an issue beyond its row's fields.
    package static let listIssueFragment = """
        fragment listIssue on Issue {
          author { __typename } repository { owner { __typename } } assignees(first: 10) { nodes { login } }
        }
        """

    /// Whether a pull request asks the account for its review: the account
    /// is among the pending reviewers, or a team it is in is, which GitHub
    /// names as the request that asked the account.
    package static func asksViewer(pending: [String], viewerRequest: String?, viewer: String) -> Bool {
        pending.contains(viewer) || viewerRequest.map(pending.contains) == true
    }

    /// GitHub's message for each error in its answer, field errors included.
    package static func errorMessages(in outcome: GitHubCLIOutcome) -> [String] {
        guard let run = outcome.run else { return [] }
        let body = GitHubHTTPResponse(including: run.output).body
        return ((try? decoder.decode(ErrorsOnly.self, from: body))?.errors ?? []).compactMap(\.message)
    }

    private struct ErrorsOnly: Decodable {
        let errors: [GraphQLError]?
    }

    /// GitHub's `data`, or why there is none, from what the script reported.
    package static func payload<Payload: Decodable>(
        _ type: Payload.Type, of outcome: GitHubCLIOutcome, at now: Date
    ) -> Result<Payload, GitHubReadFailure> {
        guard let run = outcome.run else { return .failure(.notInstalled(isMac: outcome.isMac)) }
        switch run.route {
        case .desktopUnavailable: return .failure(.notSignedIn)
        case .desktopTimedOut: return .failure(.timedOut)
        case .failed:
            return .failure(.failed(String(localized: "The Host could not make a private temporary folder for gh.")))
        case .ran: break
        }
        let response = GitHubHTTPResponse(including: run.output)
        let envelope = try? decoder.decode(Envelope<Payload>.self, from: response.body)
        if let failure = failure(of: run, response: response, errors: envelope?.errors, message: envelope?.message,
            hasData: envelope?.data != nil, now: now)
        {
            return .failure(failure)
        }
        guard let data = envelope?.data else {
            return .failure(.failed(String(localized: "GitHub's answer could not be read.")))
        }
        return .success(data)
    }

    private static func failure(
        of run: GitHubCLIOutcome.Run, response: GitHubHTTPResponse, errors: [GraphQLError]?, message: String?,
        hasData: Bool, now: Date
    ) -> GitHubReadFailure? {
        let errors = errors ?? []
        let message = errors.compactMap(\.message).first ?? message
        if run.exitStatus == 4 || response.status == 401 { return .notSignedIn }
        // A limit on requests with no token says gh sent none.
        if (message ?? run.errorOutput).contains(GitHubCLIScript.unauthenticatedMark) { return .notSignedIn }
        let rateLimited =
            errors.contains { $0.type == "RATE_LIMITED" }
            || (response.headers["x-ratelimit-remaining"] == "0" && (!errors.isEmpty || run.exitStatus != 0))
            || ([403, 429].contains(response.status) && (message ?? run.errorOutput).localizedCaseInsensitiveContains("rate limit"))
        if rateLimited {
            return .rateLimited(retryAt: retryTime(response.headers, now: now))
        }
        // gh exits 1 whenever GitHub lists errors, even beside `data`. Errors
        // that each name a field leave the rest answered: the field comes back
        // null, as a node that is gone, hidden or behind SAML does, and the
        // read deals with that.
        if hasData, !errors.isEmpty, errors.allSatisfy(\.namesField) { return nil }
        guard run.exitStatus != 0 || !hasData else { return nil }
        if let message, !message.isEmpty { return .failed(message) }
        let words = run.errorOutput.split(whereSeparator: \.isNewline)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
            .prefix(3)
            .joined(separator: "\n")
        if !words.isEmpty { return .failed(words) }
        let status = run.exitStatus.map(String.init) ?? "?"
        return .failed(String(localized: "gh stopped with status \(status) and gave no reason."))
    }

    /// `retry-after` in seconds for a secondary limit, else the primary
    /// limit's reset in epoch seconds.
    package static func retryTime(_ headers: [String: String], now: Date) -> Date? {
        if let seconds = headers["retry-after"].flatMap(TimeInterval.init) {
            return now.addingTimeInterval(seconds)
        }
        if let reset = headers["x-ratelimit-reset"].flatMap(TimeInterval.init) {
            return Date(timeIntervalSince1970: reset)
        }
        return nil
    }

    // MARK: GitHub's answer

    private static let decoder: JSONDecoder = {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return decoder
    }()

    private struct Envelope<Payload: Decodable>: Decodable {
        let data: Payload?
        let errors: [GraphQLError]?
        /// A REST-style error body, such as `Bad credentials`.
        let message: String?
    }

    private struct GraphQLError: Decodable {
        let type: String?
        let message: String?
        /// Whether the error names the field it is about (`path`), as a
        /// field error does and a request error does not.
        let namesField: Bool

        private enum CodingKeys: String, CodingKey { case type, message, path }

        /// A `path` entry: a field name or a list index.
        private struct PathEntry: Decodable {
            init(from decoder: any Decoder) throws {
                let value = try decoder.singleValueContainer()
                if (try? value.decode(String.self)) == nil { _ = try value.decode(Int.self) }
            }
        }

        init(from decoder: any Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            type = try container.decodeIfPresent(String.self, forKey: .type)
            message = try container.decodeIfPresent(String.self, forKey: .message)
            let path = (try? container.decodeIfPresent([PathEntry].self, forKey: .path)) ?? nil
            namesField = !(path ?? []).isEmpty
        }
    }

    package struct Viewer: Decodable {
        package let login: String

        package init(login: String) {
            self.login = login
        }
    }

    /// A node that does not decode, such as one GitHub hid, is left out
    /// rather than failing the read.
    package struct Lossy<Value: Decodable>: Decodable {
        package let value: Value?

        package init(from decoder: any Decoder) throws {
            value = try? Value(from: decoder)
        }
    }

    package struct Login: Decodable {
        package let login: String

        package init(login: String) {
            self.login = login
        }
    }

    package struct Repository: Decodable {
        package let nameWithOwner: String
        /// Asked by the list's fragments only.
        package let owner: Typename?

        package init(nameWithOwner: String, owner: Typename?) {
            self.nameWithOwner = nameWithOwner
            self.owner = owner
        }
    }

    package struct Typename: Decodable {
        package let typename: String

        private enum CodingKeys: String, CodingKey { case typename = "__typename" }

        package init(typename: String) {
            self.typename = typename
        }
    }

    /// An item's author: the login, and whether it is a person or an app's
    /// bot where the list's fragments asked.
    package struct Author: Decodable {
        package let login: String
        package let typename: String?

        private enum CodingKeys: String, CodingKey {
            case login
            case typename = "__typename"
        }

        package init(login: String, typename: String?) {
            self.login = login
            self.typename = typename
        }
    }

    /// A pending review request's reviewer: a person's or bot's login, or a
    /// team's name.
    package struct RequestedReviewer: Decodable {
        package struct Reviewer: Decodable {
            package let login: String?
            package let name: String?

            package init(login: String?, name: String?) {
                self.login = login
                self.name = name
            }
        }

        package let requestedReviewer: Reviewer?

        package var who: String? { requestedReviewer.flatMap { $0.login ?? $0.name } }

        package init(requestedReviewer: Reviewer?) {
            self.requestedReviewer = requestedReviewer
        }
    }

    package struct Count: Decodable {
        package let totalCount: Int

        package init(totalCount: Int) {
            self.totalCount = totalCount
        }
    }

    package struct Nodes<Value: Decodable>: Decodable {
        package let nodes: [Value?]?

        package var values: [Value] { (nodes ?? []).compactMap { $0 } }

        package init(nodes: [Value?]?) {
            self.nodes = nodes
        }
    }

    package struct StateCount: Decodable {
        package let state: String
        package let count: Int

        package init(state: String, count: Int) {
            self.state = state
            self.count = count
        }
    }

    package struct CommitNode: Decodable {
        package struct Commit: Decodable {
            package struct Rollup: Decodable {
                package struct Contexts: Decodable {
                    package let checkRunCountsByState: [StateCount]?
                    package let statusContextCountsByState: [StateCount]?

                    package init(checkRunCountsByState: [StateCount]?, statusContextCountsByState: [StateCount]?) {
                        self.checkRunCountsByState = checkRunCountsByState
                        self.statusContextCountsByState = statusContextCountsByState
                    }
                }

                package let contexts: Contexts?

                package init(contexts: Contexts?) {
                    self.contexts = contexts
                }
            }

            package let statusCheckRollup: Rollup?

            package init(statusCheckRollup: Rollup?) {
                self.statusCheckRollup = statusCheckRollup
            }
        }

        package let commit: Commit?

        package init(commit: Commit?) {
            self.commit = commit
        }
    }

    package struct LabelNode: Decodable {
        package let name: String
        package let color: String?

        package init(name: String, color: String?) {
            self.name = name
            self.color = color
        }
    }

    /// A pull request or issue with the fragments' fields.
    package struct ItemNode: Decodable {
        package let id: String
        package let number: Int
        package let title: String
        package let url: String
        package let state: String
        /// An issue's; optional, so an answer recorded without it decodes.
        package let stateReason: String?
        package let updatedAt: Date
        package let isDraft: Bool?
        package let additions: Int?
        package let deletions: Int?
        package let reviewDecision: String?
        package let author: Author?
        package let repository: Repository
        package let comments: Count?
        package let commits: Nodes<CommitNode>?
        package let labels: Nodes<LabelNode>?
        /// The list's fragments ask for these; a detail asks for an issue's
        /// assignees on its own.
        package let assignees: Nodes<Login>?
        package let askedReviewers: Nodes<RequestedReviewer>?
        package let viewerAsk: RequestedReviewer?

        /// The row. `viewer`, the account's login, says whether a pull
        /// request asks it for a review where the list's fragment asked.
        package func item(kind: GitHubItem.Kind, viewer: String? = nil) -> GitHubItem {
            let state: GitHubItem.State =
                switch self.state {
                case "MERGED": .merged
                case "CLOSED": .closed
                default: isDraft == true ? .draft : .open
                }
            var asks: Bool?
            if kind == .pullRequest, let viewer, let askedReviewers {
                asks = GitHubGraphQL.asksViewer(
                    pending: askedReviewers.values.compactMap(\.who), viewerRequest: viewerAsk?.who, viewer: viewer)
            }
            return GitHubItem(
                id: id, kind: kind, repository: repository.nameWithOwner, number: number, title: title,
                url: url, author: author?.login, state: state, updatedAt: updatedAt,
                commentCount: comments?.totalCount ?? 0,
                checks: kind == .pullRequest ? checks : nil,
                review: reviewDecision.flatMap(GitHubGraphQL.review),
                additions: additions, deletions: deletions,
                labels: (labels?.values ?? []).map { GitHubLabel(name: $0.name, color: $0.color ?? "") },
                closedReason: state == .closed && kind == .issue ? closedReason : nil,
                assignees: assignees.map { $0.values.map(\.login) },
                ownerIsOrganization: repository.owner.map { $0.typename == "Organization" },
                authorIsApp: author?.typename.map { $0 == "Bot" },
                asksViewerToReview: asks)
        }

        private var closedReason: GitHubItem.ClosedReason? {
            switch stateReason {
            case "COMPLETED": .completed
            case "NOT_PLANNED", "DUPLICATE": .notPlanned
            default: nil
            }
        }

        private var checks: GitHubChecks {
            let contexts = commits?.nodes?.last??.commit?.statusCheckRollup?.contexts
            var checks = GitHubChecks(failing: 0, pending: 0, passing: 0)
            for entry in (contexts?.checkRunCountsByState ?? []) + (contexts?.statusContextCountsByState ?? []) {
                switch entry.state {
                case "FAILURE", "ERROR", "TIMED_OUT", "STARTUP_FAILURE", "ACTION_REQUIRED", "CANCELLED":
                    checks.failing += entry.count
                case "PENDING", "EXPECTED", "IN_PROGRESS", "QUEUED", "WAITING", "REQUESTED":
                    checks.pending += entry.count
                case "SUCCESS", "NEUTRAL", "SKIPPED":
                    checks.passing += entry.count
                default:
                    break
                }
            }
            return checks
        }
    }

    private static func review(_ decision: String) -> GitHubReviewDecision? {
        switch decision {
        case "APPROVED": .approved
        case "CHANGES_REQUESTED": .changesRequested
        case "REVIEW_REQUIRED": .reviewRequired
        default: nil
        }
    }
}
