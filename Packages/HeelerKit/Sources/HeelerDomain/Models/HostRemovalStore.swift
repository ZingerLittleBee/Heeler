import Foundation
import Observation
import HeelerCore

package struct HostRemovalRequest: Equatable {
    package let hosts: [Host]
    package var deletesNotificationKey = false
    package var leavesNotificationsBehind = false
    package var turnsOffServer: String?

    private var machines: [HostMachine] { HostMachine.grouped(hosts) }

    package var title: String {
        if let turnsOffServer, let record = hosts.first {
            return String(localized: "Remove \(turnsOffServer) from \(record.machineName)?")
        }
        let machines = machines
        if machines.count == 1, let machine = machines.first {
            return String(localized: "Remove \(machine.name)?")
        }
        return String(localized: "Remove \(machines.count) Hosts?")
    }

    package var actionTitle: String {
        if turnsOffServer != nil { return String(localized: "Remove Server") }
        return machines.count == 1 ? String(localized: "Remove Host") : String(localized: "Remove Hosts")
    }

    package var message: String {
        let reachesOneHost = machines.count == 1
        let unreachable =
            reachesOneHost
            ? String(localized: "Heeler can't reach this Host, so it may keep sending notifications to this device. Connect to it first to stop them.")
            : String(localized: "Heeler can't reach some of these Hosts, so they may keep sending notifications to this device. Connect to them first to stop those notifications.")
        if turnsOffServer != nil {
            var sentences = [
                String(localized: "Its Agents, Terminals and notifications leave this device, and its Notification Key is deleted from the Keychain.")
            ]
            if leavesNotificationsBehind { sentences.append(unreachable) }
            return sentences.joinedAsSentences()
        }
        var sentences = [
            deletesNotificationKey
                ? String(localized: "This permanently deletes the Host configuration, its trusted host key, any saved password, and the Notification Key from the Keychain.")
                : String(localized: "This permanently deletes the Host configuration, its trusted host key, and any saved password from the Keychain.")
        ]
        if leavesNotificationsBehind { sentences.append(unreachable) }
        sentences.append(String(localized: "This cannot be undone."))
        return sentences.joinedAsSentences()
    }

    package init(
        hosts: [Host],
        deletesNotificationKey: Bool = false,
        leavesNotificationsBehind: Bool = false,
        turnsOffServer: String? = nil
    ) {
        self.hosts = hosts
        self.deletesNotificationKey = deletesNotificationKey
        self.leavesNotificationsBehind = leavesNotificationsBehind
        self.turnsOffServer = turnsOffServer
    }
}

package struct HostRemovalDependencies: Sendable {
    package var inFlight = HostRemovalsInFlight()
    package var isConnected: @MainActor @Sendable (Host.ID) -> Bool = { _ in false }
    package var hasNotificationKey: @MainActor @Sendable (Host.ID) -> Bool = { _ in false }
    package var revokeNotifications: @MainActor @Sendable (Host) async -> Void = { _ in }
    package var forgetNotificationKey: @MainActor @Sendable (Host.ID) throws -> Void = { _ in }
    package var didRemoveHost: @MainActor @Sendable (Host.ID) -> Void = { _ in }
    package var forgetHostRecords: @MainActor @Sendable (Host.ID) async -> Void = { _ in }
    package var forgetHostDirectory: @MainActor @Sendable (HostMachine.Connection) -> Void = { _ in }
    package var copyHostKeyTrust: @MainActor @Sendable (_ from: Host.ID, _ to: Host.ID) async -> Void = { _, _ in }

    package init(
        inFlight: HostRemovalsInFlight = HostRemovalsInFlight(),
        isConnected: @escaping @MainActor @Sendable (Host.ID) -> Bool = { _ in false },
        hasNotificationKey: @escaping @MainActor @Sendable (Host.ID) -> Bool = { _ in false },
        revokeNotifications: @escaping @MainActor @Sendable (Host) async -> Void = { _ in },
        forgetNotificationKey: @escaping @MainActor @Sendable (Host.ID) throws -> Void = { _ in },
        didRemoveHost: @escaping @MainActor @Sendable (Host.ID) -> Void = { _ in },
        forgetHostRecords: @escaping @MainActor @Sendable (Host.ID) async -> Void = { _ in },
        forgetHostDirectory: @escaping @MainActor @Sendable (HostMachine.Connection) -> Void = { _ in },
        copyHostKeyTrust: @escaping @MainActor @Sendable (_ from: Host.ID, _ to: Host.ID) async -> Void = { _, _ in }
    ) {
        self.inFlight = inFlight
        self.isConnected = isConnected
        self.hasNotificationKey = hasNotificationKey
        self.revokeNotifications = revokeNotifications
        self.forgetNotificationKey = forgetNotificationKey
        self.didRemoveHost = didRemoveHost
        self.forgetHostRecords = forgetHostRecords
        self.forgetHostDirectory = forgetHostDirectory
        self.copyHostKeyTrust = copyHostKeyTrust
    }
}

extension HostRemovalDependencies {
    @MainActor
    package static func app(
        console: ConsoleStore,
        notificationPreferences: NotificationPreferencesStore,
        liveActivities: HostLiveActivityCoordinator,
        knownHosts: any KnownHostsStore = UserDefaultsKnownHostsStore.shared,
        recentLaunches: RecentLaunchStore = RecentLaunchStore(),
        revokeTimeout: Duration = .seconds(6)
    ) -> HostRemovalDependencies {
        HostRemovalDependencies(
            isConnected: { [weak console] id in console?.canReachNotificationFiles(id) == true },
            hasNotificationKey: { [weak notificationPreferences] id in
                notificationPreferences?.hasNotificationKey(for: id) ?? false
            },
            revokeNotifications: { [weak console, weak notificationPreferences] host in
                await notificationPreferences?.revokeRegistration(
                    for: host, isConnected: console?.canReachNotificationFiles(host.id) == true,
                    timeout: revokeTimeout)
            },
            forgetNotificationKey: { [weak notificationPreferences] id in
                try notificationPreferences?.forgetNotificationKey(for: id)
            },
            didRemoveHost: { [weak liveActivities] id in
                liveActivities?.forgetHost(id)
            },
            forgetHostRecords: { [weak console] id in
                await knownHosts.forgetHost(id)
                recentLaunches.forgetWorkspace(for: id)
                recentLaunches.forgetHost(id)
                await console?.forgetRemovedHost(id)
            },
            forgetHostDirectory: { connection in
                recentLaunches.forgetDirectory(for: connection)
            },
            copyHostKeyTrust: { source, record in
                await knownHosts.copyTrust(from: source, to: record)
            })
    }
}

@MainActor
@Observable
package final class HostRemovalsInFlight {
    package private(set) var hostIDs: Set<Host.ID> = []

    package nonisolated init() {}

    package func contains(_ id: Host.ID) -> Bool {
        hostIDs.contains(id)
    }

    fileprivate func begin(_ ids: [Host.ID]) {
        hostIDs.formUnion(ids)
    }

    fileprivate func end(_ ids: [Host.ID]) {
        hostIDs.subtract(ids)
    }
}

@MainActor
@Observable
package final class HostRemovalStore {
    package private(set) var errorMessage: String?
    package private(set) var pendingRequest: HostRemovalRequest?

    @ObservationIgnored
    private let store: HostStore

    package init(store: HostStore) {
        self.store = store
    }

    package func requestRemoval(
        _ ids: [Host.ID],
        dependencies: HostRemovalDependencies = HostRemovalDependencies()
    ) {
        let requestedIDs = Set(ids)
        let hosts = store.hosts.filter {
            requestedIDs.contains($0.id) && !dependencies.inFlight.contains($0.id)
        }
        guard !hosts.isEmpty else { return }
        let keyed = hosts.filter { dependencies.hasNotificationKey($0.id) }
        pendingRequest = HostRemovalRequest(
            hosts: hosts,
            deletesNotificationKey: !keyed.isEmpty,
            leavesNotificationsBehind: keyed.contains { !dependencies.isConnected($0.id) })
    }

    package func turnOff(
        _ id: Host.ID,
        dependencies: HostRemovalDependencies = HostRemovalDependencies()
    ) async {
        guard let record = store.hosts.first(where: { $0.id == id }), !dependencies.inFlight.contains(id)
        else { return }
        let hasKey = dependencies.hasNotificationKey(id)
        let request = HostRemovalRequest(
            hosts: [record],
            deletesNotificationKey: hasKey,
            leavesNotificationsBehind: hasKey && !dependencies.isConnected(id),
            turnsOffServer: record.serverKey?.label ?? record.serverKind.displayName)
        if hasKey {
            pendingRequest = request
        } else {
            await confirmRemoval(request, dependencies: dependencies)
        }
    }

    package func cancelRemoval() {
        pendingRequest = nil
    }

    package func confirmRemoval(
        _ request: HostRemovalRequest,
        dependencies: HostRemovalDependencies = HostRemovalDependencies()
    ) async {
        pendingRequest = nil
        let inFlight = dependencies.inFlight
        let hosts = request.hosts.filter { !inFlight.contains($0.id) }
        inFlight.begin(hosts.map(\.id))
        defer { inFlight.end(hosts.map(\.id)) }
        if request.turnsOffServer != nil, let server = hosts.first {
            do {
                if let held = try store.holdHost(beyond: server.id) {
                    await dependencies.copyHostKeyTrust(server.id, held.id)
                }
            } catch {
                errorMessage = String(localized: "The Server could not be turned off.")
                return
            }
        }
        for host in hosts {
            await dependencies.revokeNotifications(host)
            do {
                try dependencies.forgetNotificationKey(host.id)
                try store.remove(host.id)
            } catch HostStoreError.unknownHost {
            } catch {
                errorMessage = String(localized: "The Host could not be removed. Its saved credentials may still be in the Keychain.")
                return
            }
            dependencies.didRemoveHost(host.id)
            await dependencies.forgetHostRecords(host.id)
        }
        if request.turnsOffServer == nil {
            for connection in Set(hosts.map(HostMachine.Connection.init))
            where !store.hosts.contains(where: { HostMachine.Connection($0) == connection }) {
                dependencies.forgetHostDirectory(connection)
            }
        }
    }

    package func dismissError() {
        errorMessage = nil
    }
}

