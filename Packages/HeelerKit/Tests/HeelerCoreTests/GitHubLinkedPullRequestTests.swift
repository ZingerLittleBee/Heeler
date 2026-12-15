import Foundation
import Testing

@testable import HeelerCore

@Suite("GitHub issue detail: linked pull requests")
struct GitHubLinkedPullRequestTests {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    private let issue = GitHubItem(
        id: "I_1", kind: .issue, repository: "owner/repo", number: 1207, title: "Show linked pull requests",
        url: "https://github.com/owner/repo/issues/1207", author: "kevin", state: .open,
        updatedAt: Date(timeIntervalSince1970: 1_799_000_000), commentCount: 3, labels: [])

    private func pullRequest(
        id: String, number: Int, state: String, isDraft: Bool = false, author: String, updatedAt: String,
        checks: String = "[]"
    ) -> String {
        """
        {"__typename":"PullRequest","id":"\(id)","number":\(number),"title":"PR \(number)",
         "url":"https://github.com/owner/repo/pull/\(number)","isDraft":\(isDraft),"state":"\(state)",
         "updatedAt":"\(updatedAt)","additions":3,"deletions":1,"reviewDecision":null,
         "author":{"login":"\(author)"},"repository":{"nameWithOwner":"owner/repo"},"comments":{"totalCount":0},
         "labels":{"nodes":[]},
         "commits":{"nodes":[{"commit":{"statusCheckRollup":{"contexts":{"checkRunCountsByState":\(checks),"statusContextCountsByState":[]}}}}]}}
        """
    }

    private func jsonString(_ text: String) -> String {
        String(decoding: (try? JSONEncoder().encode(text)) ?? Data("\"\"".utf8), as: UTF8.self)
    }

    private func comment(id: String, login: String, association: String, at: String, body: String) -> String {
        """
        {"id":"\(id)","author":{"__typename":"User","login":"\(login)"},"authorAssociation":"\(association)",
         "createdAt":"\(at)","body":\(jsonString(body)),"bodyHTML":"","isMinimized":false,"minimizedReason":null}
        """
    }

    private func read(events: [String], comments: [String] = []) -> GitHubItemDetail? {
        let json = """
            {"data":{"viewer":{"login":"kevin"},"node":{"__typename":"Issue",
             "id":"I_1","number":1207,"title":"Show linked pull requests","url":"https://github.com/owner/repo/issues/1207",
             "state":"OPEN","stateReason":null,"updatedAt":"2027-01-15T08:00:00Z","author":{"login":"kevin"},
             "repository":{"nameWithOwner":"owner/repo","defaultBranchRef":{"name":"main"}},
             "comments":{"totalCount":\(comments.count)},"labels":{"nodes":[]},
             "body":"The body","bodyHTML":"<p>The body</p>","assignees":{"nodes":[{"login":"maintainer"}]},
             "linkedFrom":{"nodes":[\(events.joined(separator: ","))]},
             "latestComments":{"pageInfo":{"hasPreviousPage":false},"nodes":[\(comments.joined(separator: ","))]}}}}
            """
        let nonce = "frame-nonce"
        let stdout = "\n\(nonce) osLinux\n\n\(nonce) route exec\n\n\(nonce) rc0\n\n\(nonce) out\n\(json)\n\(nonce) err\n\n\(nonce) done\n"
        guard let outcome = GitHubCLIOutcome(stdout: Data(stdout.utf8), nonce: nonce) else { return nil }
        return try? GitHubDetailRead.result(of: outcome, for: issue, at: now).get()
    }

    private func cross(_ source: String, closes: Bool) -> String {
        "{\"__typename\":\"CrossReferencedEvent\",\"willCloseTarget\":\(closes),\"source\":\(source)}"
    }

    @Test func linkedPullRequestsAreDedupedAndOrdered() throws {
        let merged = pullRequest(id: "PR_m", number: 1100, state: "MERGED", author: "maintainer", updatedAt: "2027-01-10T00:00:00Z")
        let open = pullRequest(
            id: "PR_o", number: 1300, state: "OPEN", author: "maintainer", updatedAt: "2027-01-14T00:00:00Z",
            checks: "[{\"state\":\"SUCCESS\",\"count\":4},{\"state\":\"FAILURE\",\"count\":1}]")
        let draft = pullRequest(id: "PR_d", number: 1301, state: "OPEN", isDraft: true, author: "kevin", updatedAt: "2027-01-15T00:00:00Z")
        let closed = pullRequest(id: "PR_c", number: 1050, state: "CLOSED", author: "other", updatedAt: "2027-01-16T00:00:00Z")
        let sibling = """
            {"__typename":"Issue"}
            """
        let detail = try #require(
            read(events: [
                cross(merged, closes: false), cross(open, closes: false), cross(open, closes: true),
                cross(sibling, closes: false), cross(closed, closes: false),
                "{\"__typename\":\"ConnectedEvent\",\"subject\":\(draft)}",
            ]))
        let linked = detail.linkedPullRequests
        #expect(linked.map(\.item.number) == [1301, 1300, 1100, 1050])
        #expect(linked.map(\.item.state) == [.draft, .open, .merged, .closed])
        #expect(linked.map(\.closes) == [true, true, false, false])
        #expect(linked[1].item.author == "maintainer")
        #expect(linked[1].item.checks == GitHubChecks(failing: 1, pending: 0, passing: 4))
        #expect(detail.assignees == ["maintainer"])
    }

    @Test func linkedPullRequestsWithSameUpdateTimeOrderById() throws {
        let sameTime = "2027-01-14T00:00:00Z"
        let second = pullRequest(id: "PR_b", number: 1302, state: "OPEN", author: "other", updatedAt: sameTime)
        let first = pullRequest(id: "PR_a", number: 1305, state: "OPEN", author: "maintainer", updatedAt: sameTime)
        let detail = try #require(
            read(events: [
                cross(second, closes: false),
                cross(first, closes: false),
            ]))
        #expect(detail.linkedPullRequests.map(\.item.id) == ["PR_a", "PR_b"])
        #expect(detail.linkedPullRequests.map(\.item.number) == [1305, 1302])
    }

    @Test func noReferencesLeavesNoLinkedPullRequests() throws {
        let detail = try #require(read(events: []))
        #expect(detail.linkedPullRequests.isEmpty)
    }

    @Test func commentsForTheViewerAreTheMaintainersAndMentionsNewestFirst() throws {
        let detail = try #require(
            read(
                events: [],
                comments: [
                    comment(id: "c1", login: "maintainer", association: "OWNER", at: "2027-01-10T00:00:00Z", body: "I'm on this"),
                    comment(id: "c2", login: "passerby", association: "NONE", at: "2027-01-11T00:00:00Z", body: "me too"),
                    comment(id: "c3", login: "passerby", association: "NONE", at: "2027-01-12T00:00:00Z", body: "cc @Kevin, is this still wanted?"),
                    comment(id: "c4", login: "passerby", association: "NONE", at: "2027-01-13T00:00:00Z", body: "cc @kevin-other"),
                    comment(id: "c5", login: "kevin", association: "CONTRIBUTOR", at: "2027-01-14T00:00:00Z", body: "@kevin note to self"),
                    comment(id: "c6", login: "helper", association: "COLLABORATOR", at: "2027-01-15T00:00:00Z", body: "PR coming"),
                ]))
        #expect(detail.commentsForViewer().map(\.id) == ["c6", "c3", "c1"])
        #expect(detail.commentsForViewer(limit: 1).map(\.id) == ["c6"])
    }

    @Test func mentionNeedsTheWholeLogin() {
        func tags(_ body: String) -> Bool {
            GitHubComment(id: "x", author: "a", authorIsApp: false, createdAt: Date(), body: body, media: [], hiddenReason: nil)
                .mentions("kevin")
        }
        #expect(tags("@kevin"))
        #expect(tags("hi @Kevin, thanks"))
        #expect(!tags("@kevin-other"))
        #expect(!tags("@kevinx"))
        #expect(!tags("mail me@kevin"))
        #expect(!tags("kevin"))
    }
}
