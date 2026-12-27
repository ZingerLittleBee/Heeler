import Foundation
import Observation
import HeelerCore

@MainActor
@Observable
package final class NotificationChoices {
    package struct Legacy: Sendable {
        package var registeredIDs: Set<Host.ID>
        package var rexBannerDone: [Host.ID: Bool]
        package var liveActivityIDs: Set<Host.ID>
        package var detailedAlertIDs: Set<Host.ID>

        package init(
            registeredIDs: Set<Host.ID> = [],
            rexBannerDone: [Host.ID: Bool] = [:],
            liveActivityIDs: Set<Host.ID> = [],
            detailedAlertIDs: Set<Host.ID> = []
        ) {
            self.registeredIDs = registeredIDs
            self.rexBannerDone = rexBannerDone
            self.liveActivityIDs = liveActivityIDs
            self.detailedAlertIDs = detailedAlertIDs
        }
    }

    private struct Stored: Codable, Equatable {
        var isOn = false
        var done: Bool?
        var learnsDone = false
        var liveActivity = false
        var detailedAlerts = false
        var bannerSound: Bool?
        var inAppBanners: Bool?
        var offIDs: Set<UUID> = []
        var knownIDs: Set<UUID> = []
    }

    private static let defaultsKey = "notifications.choices"

    private var stored: Stored
    package private(set) var isSettled: Bool
    package private(set) var revision = 0
    package private(set) var isAwaitingProtectedData = false
    @ObservationIgnored private nonisolated(unsafe) let defaults: UserDefaults?
    @ObservationIgnored private let isProtectedDataAvailable: @MainActor () -> Bool

    package init(
        defaults: UserDefaults? = nil,
        isProtectedDataAvailable: @escaping @MainActor () -> Bool = { ProtectedData.isAvailable }
    ) {
        self.defaults = defaults
        self.isProtectedDataAvailable = isProtectedDataAvailable
        stored = Stored()
        isSettled = defaults == nil
        if let defaults, defaults.data(forKey: Self.defaultsKey) == nil, !isProtectedDataAvailable() {
            isAwaitingProtectedData = true
        } else {
            load()
        }
    }

    @discardableResult
    package func reloadIfAwaitingProtectedData() -> Bool {
        guard isAwaitingProtectedData, isProtectedDataAvailable() else { return false }
        isAwaitingProtectedData = false
        load()
        revision += 1
        return true
    }

    private func load() {
        if let data = defaults?.data(forKey: Self.defaultsKey),
            let decoded = try? JSONDecoder().decode(Stored.self, from: data)
        {
            stored = decoded
            isSettled = true
        }
    }

    package var isOn: Bool { stored.isOn }
    package var done: Bool { stored.done ?? true }
    package var decidesDone: Bool { stored.done != nil }
    package var liveActivity: Bool { stored.liveActivity }
    package var detailedAlerts: Bool { stored.detailedAlerts }
    package var bannerSound: Bool { stored.bannerSound ?? true }
    package var inAppBanners: Bool { stored.inAppBanners ?? true }

    package var triggers: NotificationTriggerPreferences {
        NotificationTriggerPreferences(blocked: true, done: done)
    }

    package func isIncluded(_ id: Host.ID) -> Bool { !stored.offIDs.contains(id) }

    package func wants(_ id: Host.ID) -> Bool { stored.isOn && isIncluded(id) }

    package func setOn(_ on: Bool) { update { $0.isOn = on } }

    package func setDone(_ done: Bool) {
        update {
            $0.done = done
            $0.learnsDone = false
        }
    }

    package func setLiveActivity(_ on: Bool) { update { $0.liveActivity = on } }

    package func setDetailedAlerts(_ on: Bool) { update { $0.detailedAlerts = on } }

    package func setBannerSound(_ on: Bool) { update { $0.bannerSound = on } }

    package func setInAppBanners(_ on: Bool) { update { $0.inAppBanners = on } }

    package func setIncluded(_ on: Bool, for ids: some Sequence<Host.ID>) {
        update {
            if on {
                $0.offIDs.subtract(ids)
            } else {
                $0.offIDs.formUnion(ids)
            }
        }
    }

    package func learnDone(_ done: Bool) {
        guard stored.learnsDone || stored.done == nil else { return }
        guard stored.done != true, stored.done != done else { return }
        update { $0.done = done }
    }

    package func noteCatalog(_ hosts: [Host]) {
        guard !isAwaitingProtectedData else { return }
        var next = stored
        for machine in HostMachine.grouped(hosts) {
            let servers = machine.servers.map(\.id)
            let new = servers.filter { !next.knownIDs.contains($0) }
            guard !new.isEmpty else { continue }
            let known = servers.filter { next.knownIDs.contains($0) }
            if !known.isEmpty, known.allSatisfy(next.offIDs.contains) {
                next.offIDs.formUnion(new)
            }
            next.knownIDs.formUnion(new)
        }
        guard next != stored else { return }
        stored = next
        save()
    }

    package func settle(hosts: [Host], legacy: Legacy) {
        guard !isAwaitingProtectedData, !isSettled else { return }
        let onIDs = legacy.registeredIDs.union(legacy.rexBannerDone.keys)
        var next = Stored()
        next.isOn = !onIDs.isEmpty
        if next.isOn {
            for machine in HostMachine.grouped(hosts)
            where !machine.members.contains(where: { onIDs.contains($0.id) }) {
                next.offIDs.formUnion(machine.members.map(\.id))
            }
        }
        if legacy.registeredIDs.isEmpty {
            next.done = legacy.rexBannerDone.isEmpty ? nil : legacy.rexBannerDone.values.contains(true)
        } else {
            next.learnsDone = true
        }
        next.liveActivity = !legacy.liveActivityIDs.isEmpty
        next.detailedAlerts = !legacy.detailedAlertIDs.isEmpty
        next.knownIDs = Set(hosts.filter(\.serverKind.isConfirmed).map(\.id))
        stored = next
        isSettled = true
        save()
    }

    private func update(_ change: (inout Stored) -> Void) {
        reloadIfAwaitingProtectedData()
        guard !isAwaitingProtectedData else { return }
        var next = stored
        change(&next)
        guard next != stored else { return }
        stored = next
        save()
    }

    private func save() {
        revision += 1
        guard let defaults, let data = try? JSONEncoder().encode(stored) else { return }
        defaults.set(data, forKey: Self.defaultsKey)
    }
}
