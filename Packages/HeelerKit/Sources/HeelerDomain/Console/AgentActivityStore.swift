import Foundation
import HeelerExtensionCore
import HeelerCore

package enum ConsoleAgentSort: String, CaseIterable, Identifiable, Sendable {
    case serverOrder
    case lastActivity

    package var id: Self { self }

    package var title: String {
        switch self {
        case .serverOrder: String(localized: "Server Order")
        case .lastActivity: String(localized: "Last Activity")
        }
    }

    package var systemImage: String {
        switch self {
        case .serverOrder: "server.rack"
        case .lastActivity: "clock"
        }
    }
}

@MainActor
@Observable
package final class AgentActivityStore {
    package static let sortDefaultsKey = "console.agentSort"
    package static let stampsDefaultsKey = "console.agentActivityStamps"
    package static let statusesDefaultsKey = "console.agentActivityStatuses"
    package static let retainedStampLimit = 1000

    package private(set) var sort: ConsoleAgentSort
    @ObservationIgnored private var stamps: [String: Date]
    @ObservationIgnored private var statuses: [String: String]
    @ObservationIgnored private let defaults: UserDefaults?
    @ObservationIgnored private let now: @MainActor () -> Date
    @ObservationIgnored package var onChange: (@MainActor () -> Void)?

    package init(defaults: UserDefaults? = nil, now: @escaping @MainActor () -> Date = { Date() }) {
        self.defaults = defaults
        self.now = now
        sort = defaults?.string(forKey: Self.sortDefaultsKey).flatMap(ConsoleAgentSort.init(rawValue:))
            ?? .serverOrder
        stamps =
            defaults?.data(forKey: Self.stampsDefaultsKey)
            .flatMap { try? JSONDecoder().decode([String: Date].self, from: $0) } ?? [:]
        statuses =
            defaults?.data(forKey: Self.statusesDefaultsKey)
            .flatMap { try? JSONDecoder().decode([String: String].self, from: $0) } ?? [:]
    }

    package func select(_ sort: ConsoleAgentSort) {
        guard sort != self.sort else { return }
        self.sort = sort
        defaults?.set(sort.rawValue, forKey: Self.sortDefaultsKey)
        onChange?()
    }

    package func stamp(for id: ConsoleAgent.ID) -> Date? {
        stamps[Self.key(id)]
    }

    package func lastActivity(of id: ConsoleAgent.ID) -> Date? {
        sort == .lastActivity ? stamps[Self.key(id)] : nil
    }

    package var ordersByActivity: Bool { sort == .lastActivity }

    package func observeStatuses(of agents: [ConsoleAgent]) {
        var statusesChanged = false
        let at = now()
        for agent in agents {
            let status = agent.agent.status
            guard status != .unknown else { continue }
            let key = Self.key(agent.id)
            let since = agent.statusChangedAt
            let suffix = since.map { "@\(Int($0.timeIntervalSince1970 * 1000))" } ?? ""
            let seen = status.rawValue + suffix
            let previous = statuses[key]
            let previousStatus = previous?.split(separator: "@").first.map(String.init)
            guard previous != seen, since != nil || previousStatus != status.rawValue else { continue }
            statuses[key] = seen
            statusesChanged = true
            let wasOnlyRead =
                status == .idle && previousStatus == AgentStatus.done.rawValue
                && (since == nil || previous == AgentStatus.done.rawValue + suffix)
            if previous != nil || since != nil, !wasOnlyRead {
                stamps[key] = max(stamps[key] ?? .distantPast, min(since ?? at, at))
            }
        }
        if statusesChanged { persist() }
    }

    package func noteInput(to id: ConsoleAgent.ID) {
        record(id)
    }

    package func noteTranscriptOutput(of id: ConsoleAgent.ID) {
        record(id)
    }

    private func record(_ id: ConsoleAgent.ID) {
        stamps[Self.key(id)] = now()
        persist()
        if sort == .lastActivity { onChange?() }
    }

    private func persist() {
        if stamps.count > Self.retainedStampLimit {
            let kept = stamps.sorted { $0.value > $1.value }.prefix(Self.retainedStampLimit)
            stamps = Dictionary(uniqueKeysWithValues: kept.map { ($0.key, $0.value) })
        }
        if statuses.count > 2 * Self.retainedStampLimit {
            statuses = statuses.filter { stamps[$0.key] != nil }
        }
        guard let defaults else { return }
        defaults.set(try? JSONEncoder().encode(stamps), forKey: Self.stampsDefaultsKey)
        defaults.set(try? JSONEncoder().encode(statuses), forKey: Self.statusesDefaultsKey)
    }

    private static func key(_ id: ConsoleAgent.ID) -> String {
        "\(id.hostID.uuidString)/\(id.paneID)"
    }
}
