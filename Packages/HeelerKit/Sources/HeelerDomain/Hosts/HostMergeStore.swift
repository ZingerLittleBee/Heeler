import Foundation
import Observation
import HeelerCore

package struct HostMergeDependencies: Sendable {
    package var removal = HostRemovalDependencies()
    package var knownHosts: any KnownHostsStore = InMemoryKnownHostsStore()
    package var moveRecords: @MainActor @Sendable (_ from: Host.ID, _ into: Host.ID) async -> Void = { _, _ in }
    package var mergeDirectories:
        @MainActor @Sendable (_ from: [HostMachine.Connection], _ to: HostMachine.Connection) -> Void = { _, _ in }
    package var moveLiveActivity: @MainActor @Sendable (_ from: Host.ID, _ into: Host.ID) -> Void = { _, _ in }

    package init(
        removal: HostRemovalDependencies = HostRemovalDependencies(),
        knownHosts: any KnownHostsStore = InMemoryKnownHostsStore(),
        moveRecords: @escaping @MainActor @Sendable (Host.ID, Host.ID) async -> Void = { _, _ in },
        mergeDirectories: @escaping @MainActor @Sendable ([HostMachine.Connection], HostMachine.Connection) -> Void = {
            _, _ in
        },
        moveLiveActivity: @escaping @MainActor @Sendable (Host.ID, Host.ID) -> Void = { _, _ in }
    ) {
        self.removal = removal
        self.knownHosts = knownHosts
        self.moveRecords = moveRecords
        self.mergeDirectories = mergeDirectories
        self.moveLiveActivity = moveLiveActivity
    }
}

@MainActor
@Observable
package final class HostMergeStore {
    private static let dismissedKey = "host-merge-dismissed"

    package private(set) var proposals: [HostMergeProposal] = []
    package private(set) var errorMessage: String?
    package private(set) var isMerging = false

    @ObservationIgnored private let store: HostStore
    @ObservationIgnored private nonisolated(unsafe) let defaults: UserDefaults

    package init(store: HostStore, defaults: UserDefaults = .standard) {
        self.store = store
        self.defaults = defaults
    }

    package var proposal: HostMergeProposal? { proposals.first }

    package func refresh(dependencies: HostMergeDependencies) async {
        guard !isMerging else { return }
        var trusted: [Host.ID: Set<HostKeyFingerprint>] = [:]
        for host in store.hosts {
            let key = HostKeyTrust.hostKey(host.id)
            trusted[host.id] = Set(await dependencies.knownHosts.fingerprints(host: key.host, port: key.port))
        }
        proposals = HostMergeFinder.proposals(
            machines: store.machines, trustedKeys: trusted,
            hasNotificationKey: dependencies.removal.hasNotificationKey,
            dismissed: dismissedKeys)
    }

    package func dismiss(_ proposal: HostMergeProposal) {
        defaults.set(Array(dismissedKeys.union([proposal.dismissalKey])).sorted(), forKey: Self.dismissedKey)
        proposals.removeAll { $0.id == proposal.id }
    }

    package func dismissError() {
        errorMessage = nil
    }

    @discardableResult
    package func merge(_ proposal: HostMergeProposal, dependencies: HostMergeDependencies) async -> Bool {
        guard !isMerging else { return false }
        isMerging = true
        defer { isMerging = false }
        let plan = HostMergePlan(keep: proposal.keep, fold: proposal.fold)
        let previous = [proposal.keep.id, proposal.fold.id]
        let folded = plan.folds.compactMap { fold in store.hosts.first { $0.id == fold.from } }
        do {
            try store.merge(plan)
        } catch {
            errorMessage = String(localized: "The Hosts could not be merged.")
            return false
        }
        if let anchor = plan.survivors.first {
            for id in plan.survivors.dropFirst() {
                let key = HostKeyTrust.hostKey(id)
                if await dependencies.knownHosts.fingerprints(host: key.host, port: key.port).isEmpty {
                    await dependencies.knownHosts.copyTrust(from: anchor, to: id)
                }
            }
        }
        if let merged = store.machine(containing: plan.survivors.first ?? UUID()) {
            dependencies.mergeDirectories(previous, merged.id)
        }
        for fold in plan.folds {
            await dependencies.moveRecords(fold.from, fold.into)
            dependencies.moveLiveActivity(fold.from, fold.into)
        }
        for host in folded {
            await dependencies.removal.revokeNotifications(host)
            try? dependencies.removal.forgetNotificationKey(host.id)
        }
        do {
            try store.removeFolded(plan)
        } catch {
            errorMessage = String(localized: "The Hosts were merged, but a duplicate could not be removed.")
        }
        for host in folded {
            dependencies.removal.didRemoveHost(host.id)
            await dependencies.removal.forgetHostRecords(host.id)
        }
        proposals.removeAll { $0.id == proposal.id }
        return true
    }

    private var dismissedKeys: Set<String> {
        Set(defaults.stringArray(forKey: Self.dismissedKey) ?? [])
    }
}

extension HostMergeDependencies {
    @MainActor
    package static func app(
        console: ConsoleStore,
        notificationPreferences: NotificationPreferencesStore,
        liveActivities: HostLiveActivityCoordinator,
        knownHosts: any KnownHostsStore = UserDefaultsKnownHostsStore.shared,
        recentLaunches: RecentLaunchStore = RecentLaunchStore()
    ) -> HostMergeDependencies {
        HostMergeDependencies(
            removal: HostRemovalDependencies.app(
                console: console, notificationPreferences: notificationPreferences,
                liveActivities: liveActivities, knownHosts: knownHosts, recentLaunches: recentLaunches),
            knownHosts: knownHosts,
            moveRecords: { [weak console] source, destination in
                recentLaunches.moveHost(from: source, to: destination)
                await console?.moveHostRecords(from: source, to: destination)
            },
            mergeDirectories: { sources, destination in
                recentLaunches.mergeDirectories(from: sources, to: destination)
            },
            moveLiveActivity: { [weak liveActivities] source, destination in
                guard let preferences = liveActivities?.preferences, preferences.isEnabled(for: source),
                    !preferences.isEnabled(for: destination)
                else { return }
                preferences.setEnabled(true, for: destination)
            })
    }
}
