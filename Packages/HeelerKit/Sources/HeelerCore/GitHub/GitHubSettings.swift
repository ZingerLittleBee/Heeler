import Foundation
import Observation

/// Whether the Console shows the GitHub tab, on by default, which Host it
/// reads, each segment's filters, and Merge's Delete Branch as the user last
/// left it. Off, no gh runs and the device keeps no lists.
@MainActor
@Observable
package final class GitHubSettings {
    package static let enabledKey = "github.enabled"
    private static let hostKey = "github.host"
    private static let mergeDeletesBranchKey = "github.merge.deletesBranch"
    private static let pullRequestFilterKey = "github.filter.pullRequests"
    private static let issueFilterKey = "github.filter.issues"

    package private(set) var isEnabled: Bool
    private var stateRevision: UInt64 = 0
    @ObservationIgnored private var hasLoadedDetails = false
    @ObservationIgnored private var loadedSelectedHostID: Host.ID?
    @ObservationIgnored private var loadedMergeDeletesBranch = true
    @ObservationIgnored private var loadedPullRequestFilter: GitHubListFilter?
    @ObservationIgnored private var loadedIssueFilter: GitHubListFilter?

    @ObservationIgnored private nonisolated(unsafe) let defaults: UserDefaults

    package var selectedHostID: Host.ID? {
        _ = stateRevision
        ensureDetailsLoaded()
        return loadedSelectedHostID
    }

    package var mergeDeletesBranch: Bool {
        _ = stateRevision
        ensureDetailsLoaded()
        return loadedMergeDeletesBranch
    }

    package var pullRequestFilter: GitHubListFilter {
        _ = stateRevision
        if let loadedPullRequestFilter { return loadedPullRequestFilter }
        let decoded = Self.filter(defaults.data(forKey: Self.pullRequestFilterKey), for: .pullRequest)
        loadedPullRequestFilter = decoded
        return decoded
    }

    package var issueFilter: GitHubListFilter {
        _ = stateRevision
        if let loadedIssueFilter { return loadedIssueFilter }
        let decoded = Self.filter(defaults.data(forKey: Self.issueFilterKey), for: .issue)
        loadedIssueFilter = decoded
        return decoded
    }

    package init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        isEnabled = defaults.object(forKey: Self.enabledKey) as? Bool ?? true
    }

    private func ensureDetailsLoaded() {
        guard !hasLoadedDetails else { return }
        hasLoadedDetails = true
        loadedSelectedHostID = defaults.string(forKey: Self.hostKey).flatMap(UUID.init(uuidString:))
        loadedMergeDeletesBranch = defaults.object(forKey: Self.mergeDeletesBranchKey) as? Bool ?? true
    }

    package func filter(for kind: GitHubItem.Kind) -> GitHubListFilter {
        switch kind {
        case .pullRequest: pullRequestFilter
        case .issue: issueFilter
        }
    }

    package func setFilter(_ filter: GitHubListFilter, for kind: GitHubItem.Kind) {
        let filter = filter.valid(for: kind)
        guard filter != self.filter(for: kind) else { return }
        switch kind {
        case .pullRequest: loadedPullRequestFilter = filter
        case .issue: loadedIssueFilter = filter
        }
        stateRevision &+= 1
        let key = kind == .pullRequest ? Self.pullRequestFilterKey : Self.issueFilterKey
        if filter.isDefault {
            defaults.removeObject(forKey: key)
        } else if let data = try? JSONEncoder().encode(filter) {
            defaults.set(data, forKey: key)
        }
    }

    private static func filter(_ data: Data?, for kind: GitHubItem.Kind) -> GitHubListFilter {
        guard let data, let filter = try? JSONDecoder().decode(GitHubListFilter.self, from: data) else {
            return GitHubListFilter()
        }
        return filter.valid(for: kind)
    }

    package func rememberMergeDeletesBranch(_ deletes: Bool) {
        ensureDetailsLoaded()
        guard deletes != loadedMergeDeletesBranch else { return }
        loadedMergeDeletesBranch = deletes
        stateRevision &+= 1
        defaults.set(deletes, forKey: Self.mergeDeletesBranchKey)
    }

    package func setEnabled(_ enabled: Bool) {
        guard enabled != isEnabled else { return }
        isEnabled = enabled
        defaults.set(enabled, forKey: Self.enabledKey)
    }

    package func selectHost(_ id: Host.ID?) {
        ensureDetailsLoaded()
        guard id != loadedSelectedHostID else { return }
        loadedSelectedHostID = id
        stateRevision &+= 1
        defaults.set(id?.uuidString, forKey: Self.hostKey)
    }
}
