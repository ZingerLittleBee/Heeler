import Foundation
import Synchronization
import Testing

import HeelerCore
import HeelerDomain
import HeelerTransport

@Suite struct HostOffTests {
    private let routes = [HostRoute(address: "10.0.0.8"), HostRoute(address: "192.168.1.8")]

    @Test func offFlagsSurviveTheCatalogAndDefaultToOn() throws {
        var host = Host(username: "dev", authConfig: .deviceKey(), serverConfig: .herdrTUI(), routes: routes)
        host.isHostOff = true
        host.routes[0].isOff = true
        let decoded = try JSONDecoder().decode(Host.self, from: JSONEncoder().encode(host))
        #expect(decoded == host)
        #expect(decoded.isOff)

        host.isHostOff = false
        host.routes[0].isOff = false
        let json = String(decoding: try JSONEncoder().encode(host), as: UTF8.self)
        #expect(!json.contains("Off"))
    }

    @Test func aDialSkipsRoutesThatAreOff() {
        var host = Host(username: "dev", authConfig: .deviceKey(), serverConfig: .herdrTUI(), routes: routes)
        host.routes[0].isOff = true
        #expect(host.routesInUse.map(\.address) == ["192.168.1.8"])
    }

    @Test func editingAHostKeepsWhatIsOff() throws {
        var host = Host(username: "dev", authConfig: .deviceKey(), serverConfig: .herdrTUI(), routes: routes)
        host.isServerOff = true
        host.routes[1].isOff = true
        let edited = try #require(HostDraft(host: host).makeHost(id: host.id))
        #expect(edited.isServerOff)
        #expect(edited.routes.map(\.isOff) == [false, true])
    }

    @MainActor
    @Test func theStoreKeepsOneRouteOn() throws {
        let host = Host(username: "dev", authConfig: .deviceKey(), serverConfig: .herdrTUI(), routes: routes)
        let store = HostStore(volatileHosts: [host])
        try store.setRouteOff(true, at: 0, forHostOf: host.id)
        try store.setRouteOff(true, at: 1, forHostOf: host.id)
        #expect(store.hosts[0].routes.map(\.isOff) == [true, false])
        try store.removeRoute(at: 1, forHostOf: host.id)
        #expect(store.hosts[0].routes.map(\.isOff) == [false])
    }

    @MainActor
    @Test func turningAHostOnAlsoTurnsOnItsOnlyServer() throws {
        let host = Host(username: "dev", authConfig: .deviceKey(), serverConfig: .herdrTUI(), routes: routes)
        let store = HostStore(volatileHosts: [host])
        try store.setServerOff(true, id: host.id)
        try store.setHostOff(true, forHostOf: host.id)
        try store.setHostOff(false, forHostOf: host.id)
        #expect(!store.hosts[0].isOff)
    }

    @MainActor
    @Test func aTurnedOffHostIsNeverDialed() async {
        var host = Host(username: "dev", authConfig: .deviceKey(), serverConfig: .herdrTUI(), routes: routes)
        host.isHostOff = true
        let sessionsMade = Mutex<[Host.ID]>([])
        let store = ConsoleStore(snapshotRetryDelay: .milliseconds(10)) { host, subscriptions in
            sessionsMade.withLock { $0.append(host.id) }
            return EventsSession(
                subscriptions: subscriptions,
                connect: { throw TransportError.timedOut },
                keepalive: nil)
        }
        defer { store.setHosts([]) }

        store.setHosts([host])
        await store.resume()
        await store.reactivate()
        await store.retryHost(host.id)

        #expect(sessionsMade.withLock { $0 }.isEmpty)
    }

    @Test func removingAServerIsNamedRemoval() {
        let host = Host(name: "Studio", address: "studio.local", username: "dev")
        let request = HostRemovalRequest(hosts: [host], turnsOffServer: "Herdr TUI")
        #expect(request.title == "Remove Herdr TUI from Studio?")
        #expect(request.actionTitle == "Remove Server")
    }
}
