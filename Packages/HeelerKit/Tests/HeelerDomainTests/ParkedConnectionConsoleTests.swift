import Foundation
import Testing

import HeelerCore
import HeelerChatCoreTestSupport
import HeelerChatCore
import HeelerTransport
import HeelerDomain
import HeelerCoreTestSupport
import HeelerDomainTestSupport
import HeelerExtensionCore

private struct EpochResolver: OverlayRouteResolver {
    let epochs: [UUID: UInt64]

    func route(for networkID: UUID) -> OverlayRoute {
        OverlayRoute(networkName: "scripted") { _, _, _ in throw TransportError.cancelled }
    }

    func connectionEpoch(for networkID: UUID) async -> UInt64 {
        epochs[networkID] ?? 0
    }
}

@Suite("Connection stamp of a parked SSH connection")
struct ConnectionStampTests {
    private let network = UUID()
    private let overlayRoute = HostRoute(address: "100.64.0.2", overlayNetworkID: UUID())
    private let directRoute = HostRoute(address: "192.168.1.20")
    private let path = NetworkPathChanges.Signature(
        isSatisfied: true, interfaces: ["wifi:en0"], gateways: ["192.168.1.1"], defaultInterface: "en0")

    private func host() -> Host {
        Host(username: "dev", routes: [directRoute, overlayRoute])
    }

    private func stamp(
        routeID: UUID?, epochs: [UUID: UInt64], path: NetworkPathChanges.Signature?
    ) async -> ConnectionStamp {
        await ConsoleStore.connectionStamp(
            for: ScriptedTransport(routeID: routeID),
            on: host(),
            overlays: EpochResolver(epochs: epochs),
            path: path)
    }

    @Test func aConnectionOverAnOverlayRouteCarriesThatNetworksEpoch() async throws {
        let networkID = try #require(overlayRoute.overlayNetworkID)
        let stamp = await stamp(routeID: overlayRoute.id, epochs: [networkID: 7], path: path)

        #expect(stamp == ConnectionStamp(path: path, overlayEpoch: 7))
    }

    @Test func theEpochFollowsTheNetworkOfTheRouteTheConnectionReached() async throws {
        let networkID = try #require(overlayRoute.overlayNetworkID)
        let moved = await stamp(routeID: overlayRoute.id, epochs: [networkID: 8], path: path)
        let other = await stamp(routeID: overlayRoute.id, epochs: [UUID(): 9], path: path)

        #expect(moved.overlayEpoch == 8)
        #expect(other.overlayEpoch == 0)
    }

    @Test func aDirectRouteHasNoEpoch() async {
        let stamp = await stamp(routeID: directRoute.id, epochs: [network: 3], path: path)

        #expect(stamp == ConnectionStamp(path: path, overlayEpoch: nil))
    }

    @Test func aConnectionWithoutARouteHasNoEpoch() async {
        let stamp = await stamp(routeID: nil, epochs: [network: 3], path: path)

        #expect(stamp.overlayEpoch == nil)
    }

    @Test func aRouteTheHostDoesNotListHasNoEpoch() async {
        let stamp = await stamp(routeID: UUID(), epochs: [network: 3], path: path)

        #expect(stamp.overlayEpoch == nil)
    }

    @Test func anUnreadablePathStaysUnreadable() async {
        let stamp = await stamp(routeID: directRoute.id, epochs: [:], path: nil)

        #expect(stamp.path == nil)
    }
}

@MainActor
@Suite("Parked SSH connection through the Console", .timeLimit(.minutes(1)))
struct ParkedConnectionConsoleTests {
    private let openSession = SessionSnapshot.fixture(
        agents: [.fixture(paneID: "w1:p1")],
        workspaces: [.fixture(workspaceID: "w1", label: "work")])

    private func makeStore(connector: SequencedTransportConnector) -> ConsoleStore {
        ConsoleStore(snapshotRetryDelay: .milliseconds(10)) { _, subscriptions in
            EventsSession(
                subscriptions: subscriptions,
                connect: { try await connector.connect() },
                reconnectPolicy: ReconnectPolicy(
                    initialDelay: .milliseconds(10), multiplier: 2, maxDelay: .milliseconds(50)),
                keepalive: nil,
                parkedConnection: ParkedConnectionPolicy { _ in
                    ConnectionStamp(path: nil, overlayEpoch: nil)
                })
        }
    }

    private func waitUntil(
        _ comment: Comment, condition: () async -> Bool
    ) async throws {
        var budget = PollBudget(.seconds(15))
        while budget.hasTimeLeft {
            if await condition() { break }
            try await budget.nextPoll()
        }
        #expect(await condition(), comment)
    }

    @Test func aMemoryWarningWhileAwayClosesTheParkedConnection() async throws {
        let host = Host.fixture()
        let parked = ScriptedTransport(snapshot: openSession)
        let connector = SequencedTransportConnector([parked])
        let store = makeStore(connector: connector)
        defer { store.setHosts([]) }
        store.setHosts([host])
        await store.resume()
        try await waitUntil("the Host should come up connected") {
            store.hostStatuses[host.id] == .connected
        }
        try await waitUntil("its Agent should arrive") { store.agents.count == 1 }
        try await waitUntil("the pane resubscribe should settle") {
            await parked.snapshotFetchCount >= 2
        }

        await store.suspend()
        #expect(await !parked.isClosed)
        store.handleMemoryWarning()

        try await waitUntil("the parked connection should be closed") { await parked.isClosed }
    }
}
