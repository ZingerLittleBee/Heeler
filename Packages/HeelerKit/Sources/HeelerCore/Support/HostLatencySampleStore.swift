import Foundation
import Synchronization

package struct HostLatencySample: Codable, Sendable, Equatable {
    package enum Link: String, Codable, Sendable {
        case direct, overlay, jumpHost, unknown

        package init(route: HostRoute?) {
            guard let route else {
                self = .unknown
                return
            }
            if route.jumpHost != nil {
                self = .jumpHost
            } else if route.overlayNetworkID != nil {
                self = .overlay
            } else {
                self = .direct
            }
        }
    }

    package enum AppState: String, Codable, Sendable {
        case launch, resumed, steady
    }

    package let timestamp: Date
    package let milliseconds: Int
    package let link: Link
    package let appState: AppState
    package var timedOut: Bool?
}

package struct HostLatencySummary: Codable, Sendable, Equatable {
    package let link: HostLatencySample.Link
    package let appState: HostLatencySample.AppState
    package let count: Int
    package let medianMilliseconds: Int
    package let p95Milliseconds: Int
    package let maxMilliseconds: Int
    package var timedOutCount: Int?

    package static func summarize(_ samples: [HostLatencySample]) -> [HostLatencySummary] {
        struct Group: Hashable {
            let link: HostLatencySample.Link
            let appState: HostLatencySample.AppState
        }
        return Dictionary(grouping: samples) { Group(link: $0.link, appState: $0.appState) }
            .map { group, members in
                let sorted = members.filter { $0.timedOut != true }.map(\.milliseconds).sorted()
                let timedOutCount = members.count - sorted.count
                func nearestRank(_ percent: Int) -> Int {
                    sorted.isEmpty ? 0 : sorted[max(0, (sorted.count * percent + 99) / 100 - 1)]
                }
                return HostLatencySummary(
                    link: group.link,
                    appState: group.appState,
                    count: sorted.count,
                    medianMilliseconds: nearestRank(50),
                    p95Milliseconds: nearestRank(95),
                    maxMilliseconds: nearestRank(100),
                    timedOutCount: timedOutCount > 0 ? timedOutCount : nil)
            }
            .sorted { ($0.link.rawValue, $0.appState.rawValue) < ($1.link.rawValue, $1.appState.rawValue) }
    }
}

package final class HostLatencySampleStore: Sendable {
    package static let defaultCapacity = 500
    package static let settlingInterval: TimeInterval = 30
    package static let shared = HostLatencySampleStore()

    private struct State: Sendable {
        var samples: [HostLatencySample] = []
        var launchedAt: Date
        var resumedAt: Date?
        var isBackgrounded = false
    }

    package let capacity: Int
    private let state: Mutex<State>
    private let now: @Sendable () -> Date

    package init(
        capacity: Int = HostLatencySampleStore.defaultCapacity,
        now: @escaping @Sendable () -> Date = Date.init
    ) {
        self.capacity = max(1, capacity)
        self.now = now
        self.state = Mutex(State(launchedAt: now()))
    }

    package func record(_ latency: Duration?, routeID: UUID?, routes: [HostRoute], timedOut: Bool = false) {
        guard let latency else { return }
        let route = routes.first { $0.id == routeID } ?? (routes.count == 1 ? routes.first : nil)
        let components = latency.components
        let milliseconds = Int(
            (Double(components.seconds) * 1_000 + Double(components.attoseconds) / 1e15).rounded())
        let timestamp = now()
        state.withLock { state in
            guard !state.isBackgrounded else { return }
            let appState: HostLatencySample.AppState =
                if let resumedAt = state.resumedAt,
                    timestamp.timeIntervalSince(resumedAt) < Self.settlingInterval
                {
                    .resumed
                } else if state.resumedAt == nil,
                    timestamp.timeIntervalSince(state.launchedAt) < Self.settlingInterval
                {
                    .launch
                } else {
                    .steady
                }
            state.samples.append(
                HostLatencySample(
                    timestamp: timestamp,
                    milliseconds: milliseconds,
                    link: HostLatencySample.Link(route: route),
                    appState: appState,
                    timedOut: timedOut ? true : nil))
            if state.samples.count > capacity {
                state.samples.removeFirst(state.samples.count - capacity)
            }
        }
    }

    package func didEnterBackground() {
        state.withLock { $0.isBackgrounded = true }
    }

    package func didBecomeActive() {
        let timestamp = now()
        state.withLock { state in
            guard state.isBackgrounded else { return }
            state.isBackgrounded = false
            state.resumedAt = timestamp
        }
    }

    package func snapshot() -> [HostLatencySample] {
        state.withLock { $0.samples }
    }

    package func clear() {
        state.withLock { $0.samples.removeAll() }
    }
}
