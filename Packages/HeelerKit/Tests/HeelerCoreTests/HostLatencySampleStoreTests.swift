import Foundation
import Synchronization
import Testing

@testable import HeelerCore

struct HostLatencySampleStoreTests {
    private final class Clock: Sendable {
        private let value = Mutex(Date(timeIntervalSince1970: 1_000))
        var now: Date { value.withLock { $0 } }
        func advance(_ seconds: TimeInterval) { value.withLock { $0 += seconds } }
    }

    @Test func labelsLaunchResumedAndSteadyAndSkipsBackground() {
        let clock = Clock()
        let store = HostLatencySampleStore(now: { clock.now })
        let route = HostRoute(address: "example", jumpHost: nil)
        func record() {
            store.record(.milliseconds(40), routeID: route.id, routes: [route])
        }

        record()
        clock.advance(30)
        record()
        store.didEnterBackground()
        record()
        store.didBecomeActive()
        record()
        clock.advance(30)
        store.didBecomeActive()
        record()

        #expect(store.snapshot().map(\.appState) == [.launch, .steady, .resumed, .steady])
    }

    @Test func labelsLinkFromTheConnectedRoute() {
        let store = HostLatencySampleStore()
        let direct = HostRoute(address: "a", jumpHost: nil)
        let overlay = HostRoute(address: "b", jumpHost: nil, overlayNetworkID: UUID())
        let jump = HostRoute(address: "c", jumpAddress: "d")
        let routes = [direct, overlay, jump]
        for id in [direct.id, overlay.id, jump.id, nil] {
            store.record(.milliseconds(1), routeID: id, routes: routes)
        }
        store.record(nil, routeID: direct.id, routes: routes)

        #expect(store.snapshot().map(\.link) == [.direct, .overlay, .jumpHost, .unknown])
    }

    @Test func recordsTimeoutsApartFromTheLatencySummary() {
        let store = HostLatencySampleStore()
        let direct = HostRoute(address: "a", jumpHost: nil)
        let overlay = HostRoute(address: "b", jumpHost: nil, overlayNetworkID: UUID())
        let routes = [direct, overlay]
        store.record(.milliseconds(40), routeID: direct.id, routes: routes)
        store.record(.milliseconds(15_000), routeID: direct.id, routes: routes, timedOut: true)
        store.record(.milliseconds(30_000), routeID: overlay.id, routes: routes, timedOut: true)

        #expect(store.snapshot().map(\.timedOut) == [nil, true, true])
        #expect(store.snapshot().map(\.link) == [.direct, .direct, .overlay])
        #expect(
            HostLatencySummary.summarize(store.snapshot()) == [
                HostLatencySummary(
                    link: .direct, appState: .launch, count: 1, medianMilliseconds: 40,
                    p95Milliseconds: 40, maxMilliseconds: 40, timedOutCount: 1),
                HostLatencySummary(
                    link: .overlay, appState: .launch, count: 0, medianMilliseconds: 0,
                    p95Milliseconds: 0, maxMilliseconds: 0, timedOutCount: 1),
            ])
    }

    @Test func keepsTheNewestSamplesAndSummarizesThem() {
        let clock = Clock()
        let store = HostLatencySampleStore(capacity: 20, now: { clock.now })
        let route = HostRoute(address: "a", jumpHost: nil)
        for milliseconds in 1...25 {
            store.record(.milliseconds(milliseconds), routeID: route.id, routes: [route])
        }

        #expect(store.snapshot().map(\.milliseconds) == Array(6...25))
        #expect(
            HostLatencySummary.summarize(store.snapshot()) == [
                HostLatencySummary(
                    link: .direct, appState: .launch, count: 20, medianMilliseconds: 15,
                    p95Milliseconds: 24, maxMilliseconds: 25)
            ])
        #expect(HostLatencySummary.summarize([]).isEmpty)

        store.clear()
        #expect(store.snapshot().isEmpty)
    }
}
