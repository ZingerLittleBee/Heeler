import Foundation
import HeelerOverlay
import Synchronization
import Testing

@testable import Heeler

/// Events from every node of one factory, in order.
private final class EventLog: Sendable {
    let lines = Mutex<[String]>([])

    func append(_ line: String) { lines.withLock { $0.append(line) } }
    var all: [String] { lines.withLock { $0 } }
}

/// Holds a captured node status until the test changes the catalog.
private final class OverlayStatusReadGate: Sendable {
    private struct State {
        var released = false
        var waiters: [CheckedContinuation<Void, Never>] = []
    }

    private let state = Mutex(State())

    var isWaiting: Bool { state.withLock { !$0.waiters.isEmpty } }

    func wait() async {
        await withCheckedContinuation { continuation in
            let resumeNow = state.withLock { state in
                guard !state.released else { return true }
                state.waiters.append(continuation)
                return false
            }
            if resumeNow { continuation.resume() }
        }
    }

    func release() {
        let waiters = state.withLock { state in
            state.released = true
            let waiters = state.waiters
            state.waiters.removeAll()
            return waiters
        }
        for waiter in waiters { waiter.resume() }
    }
}

/// A scripted overlay node: records calls and fails as told.
private final class FakeOverlayNode: OverlayNode, Sendable {
    struct State {
        var starts = 0
        var stops = 0
        var dials: [String] = []
        var status: OverlayNodeStatus = .stopped
        var statusReadGate: OverlayStatusReadGate?
        var failure: OverlayError?
        var details = OverlayNodeDetails()
        var logouts = 0
        var logoutFailure: OverlayError?
    }

    let kind: OverlayKind
    let spec: OverlayNodeSpec
    let state = Mutex(State())
    /// "n<index>.<event>" lines shared by every node of one factory, so a
    /// test can assert ordering across an old and a new node.
    let index: Int
    let events: EventLog?
    let stopDelay: Duration?

    init(
        spec: OverlayNodeSpec, index: Int = 0, events: EventLog? = nil,
        stopDelay: Duration? = nil
    ) {
        self.spec = spec
        self.index = index
        self.events = events
        self.stopDelay = stopDelay
        switch spec {
        case .tailscale: kind = .tailscale
        case .zerotier: kind = .zerotier
        case .easytier: kind = .easytier
        case .tailcat: kind = .tailcat
        }
    }

    func start(timeout: Duration) async throws {
        let failure = state.withLock { state -> OverlayError? in
            state.starts += 1
            if state.failure == nil { state.status = .online(addresses: ["100.64.0.2"]) }
            return state.failure
        }
        if let failure { throw failure }
    }

    func dial(host: String, port: UInt16, timeout: Duration) async throws -> OverlayDialedStream {
        log("dial")
        let failure = state.withLock { state -> OverlayError? in
            state.dials.append("\(host):\(port)")
            return state.failure
        }
        if let failure { throw failure }
        return OverlayDialedStream(descriptor: -1, release: {})
    }

    func status() async -> OverlayNodeStatus {
        let (status, gate) = state.withLock { ($0.status, $0.statusReadGate) }
        await gate?.wait()
        return status
    }

    func stop() async {
        log("stop.begin")
        if let stopDelay { try? await Task.sleep(for: stopDelay) }
        state.withLock {
            $0.stops += 1
            $0.status = .stopped
        }
        log("stop.end")
    }

    func details() async -> OverlayNodeDetails {
        state.withLock { $0.details }
    }

    func logout(timeout: Duration) async throws {
        log("logout")
        let failure = state.withLock { state -> OverlayError? in
            state.logouts += 1
            state.status = .stopped
            return state.logoutFailure
        }
        if let failure { throw failure }
    }

    private func log(_ event: String) {
        events?.append("n\(index).\(event)")
    }
}

/// Builds fake nodes and keeps them for inspection, plus the ZeroTier
/// identity callback the runtime handed over.
private final class FakeNodeFactory: Sendable {
    let nodes = Mutex<[FakeOverlayNode]>([])
    let identityCallbacks = Mutex<[@Sendable (Data) -> Void]>([])
    /// Applied to each node as it is built.
    let failure = Mutex<OverlayError?>(nil)
    let events = EventLog()
    let stopDelay: Duration?

    init(stopDelay: Duration? = nil) {
        self.stopDelay = stopDelay
    }

    var make: OverlayNetworkRuntime.NodeFactory {
        { spec, identityGenerated in
            let index = self.nodes.withLock { $0.count }
            let node = FakeOverlayNode(
                spec: spec, index: index, events: self.events, stopDelay: self.stopDelay)
            let failure = self.failure.withLock { $0 }
            node.state.withLock { $0.failure = failure }
            self.nodes.withLock { $0.append(node) }
            self.identityCallbacks.withLock { $0.append(identityGenerated) }
            return node
        }
    }

    var built: [FakeOverlayNode] { nodes.withLock { $0 } }
}

private func temporaryStateRoot() -> URL {
    FileManager.default.temporaryDirectory
        .appendingPathComponent("overlay-tests-\(UUID().uuidString)", isDirectory: true)
}

private let tailnet = OverlayNetwork(
    name: "Home", settings: .tailscale(hostname: "heeler", controlURL: nil))

@Suite("Overlay Network on Host")
struct HostOverlayNetworkTests {
    @Test func hostsSavedBeforeOverlayNetworksDecodeAsDirect() throws {
        let legacy = """
            {"id":"\(UUID().uuidString)","name":"Old","address":"old.example","port":22,
             "username":"dev","authMethod":"deviceKey","jumpAddress":"","jumpPort":22,
             "jumpUsername":""}
            """

        let host = try JSONDecoder().decode(Host.self, from: Data(legacy.utf8))

        #expect(host.primaryRoute.overlayNetworkID == nil)
    }

    @Test func transportSettingsRouteOnlyHostsThatNameANetwork() async throws {
        let runtime = OverlayNetworkRuntime(
            secrets: VolatileSecretStore(), stateRoot: temporaryStateRoot(), makeNode: FakeNodeFactory().make)
        runtime.publish([.init(network: tailnet, revision: 0)])
        let policy = HostKeyPolicy(knownHosts: InMemoryKnownHostsStore()) { _ in false }

        let direct = SSHTransportSettings(
            host: Host(address: "box", username: "dev"),
            credentials: .password("x"), hostKeyPolicy: policy, overlays: runtime)
        #expect(direct.routes.first?.overlay == nil)

        let routed = SSHTransportSettings(
            host: Host(address: "box", username: "dev", overlayNetworkID: tailnet.id),
            credentials: .password("x"), hostKeyPolicy: policy, overlays: runtime)
        #expect(routed.routes.first?.overlay?.networkName == "Home")
    }
}

@MainActor
@Suite("Overlay Network store")
struct OverlayNetworkStoreTests {
    private func makeDefaults() throws -> (UserDefaults, cleanup: () -> Void) {
        let suite = "overlay-network-store-\(UUID())"
        let defaults = try #require(UserDefaults(suiteName: suite))
        return (defaults, { defaults.removePersistentDomain(forName: suite) })
    }

    private func makeRuntime(_ factory: FakeNodeFactory = FakeNodeFactory()) -> OverlayNetworkRuntime {
        OverlayNetworkRuntime(secrets: VolatileSecretStore(), stateRoot: temporaryStateRoot(), makeNode: factory.make)
    }

    @Test func networksAndSecretsPersistAcrossInstances() throws {
        let (defaults, cleanup) = try makeDefaults()
        defer { cleanup() }
        let secrets = VolatileSecretStore()
        let store = OverlayNetworkStore(defaults: defaults, secrets: secrets, runtime: makeRuntime())
        let easyTier = OverlayNetwork(
            name: "Lab", settings: .easytier(networkName: "lab", peers: ["tcp://p:1"], hostname: "h"))

        try store.add(tailnet, secret: "tskey-auth-1")
        try store.add(easyTier, secret: "shared")

        let reloaded = OverlayNetworkStore(defaults: defaults, secrets: secrets, runtime: makeRuntime())
        #expect(reloaded.networks == [tailnet, easyTier])
        #expect(reloaded.hasSecret(for: tailnet))
        #expect(
            try secrets.read(account: "overlay-easytier-secret-\(easyTier.id.uuidString)")
                == Data("shared".utf8))
    }

    @Test func updateWithoutASecretKeepsTheStoredOne() throws {
        let (defaults, cleanup) = try makeDefaults()
        defer { cleanup() }
        let secrets = VolatileSecretStore()
        let store = OverlayNetworkStore(defaults: defaults, secrets: secrets, runtime: makeRuntime())
        try store.add(tailnet, secret: "tskey-auth-1")

        var renamed = tailnet
        renamed.name = "Office"
        try store.update(renamed)

        #expect(store.networks == [renamed])
        #expect(
            try secrets.read(account: "overlay-tailscale-authkey-\(tailnet.id.uuidString)")
                == Data("tskey-auth-1".utf8))
    }

    @Test func unknownKindIsHiddenButSurvivesWrites() throws {
        let (defaults, cleanup) = try makeDefaults()
        defer { cleanup() }
        let futureID = UUID()
        let stored = """
            {"version":1,"networks":[
              {"id":"\(futureID.uuidString)","name":"Future","kind":"netbird","setupKey":"k"}
            ]}
            """
        defaults.set(Data(stored.utf8), forKey: "overlayNetworks")

        let store = OverlayNetworkStore(
            defaults: defaults, secrets: VolatileSecretStore(), runtime: makeRuntime())
        #expect(store.networks.isEmpty)
        #expect(store.catalogLoadError == nil)
        try store.add(tailnet)

        let data = try #require(defaults.data(forKey: "overlayNetworks"))
        let text = String(decoding: data, as: UTF8.self)
        #expect(text.contains("netbird"))
        #expect(text.contains("setupKey"))
        #expect(text.contains(tailnet.id.uuidString))
    }

    @Test func removalDeletesSecretsAndTheLastZeroTierTakesTheIdentity() throws {
        let (defaults, cleanup) = try makeDefaults()
        defer { cleanup() }
        let secrets = VolatileSecretStore()
        let store = OverlayNetworkStore(defaults: defaults, secrets: secrets, runtime: makeRuntime())
        let first = OverlayNetwork(name: "A", settings: .zerotier(networkID: "8056c2e21c000001"))
        let second = OverlayNetwork(name: "B", settings: .zerotier(networkID: "8056c2e21c000002"))
        try store.add(tailnet, secret: "tskey")
        try store.add(first)
        try store.add(second)
        try secrets.write(Data("identity".utf8), account: OverlaySecretAccount.zeroTierIdentity)

        try store.remove(tailnet.id)
        try store.remove(first.id)
        #expect(!store.hasSecret(for: tailnet))
        #expect(try secrets.read(account: OverlaySecretAccount.zeroTierIdentity) != nil)

        try store.remove(second.id)
        #expect(try secrets.read(account: OverlaySecretAccount.zeroTierIdentity) == nil)
        #expect(throws: OverlayNetworkStoreError.unknownNetwork) { try store.remove(second.id) }
    }

    @Test func connectRecordsTheNodeStatusOrItsFailure() async throws {
        let factory = FakeNodeFactory()
        let store = OverlayNetworkStore(volatileNetworks: [tailnet], runtime: makeRuntime(factory))

        await store.connect(tailnet.id)
        #expect(store.statuses[tailnet.id] == .online(addresses: ["100.64.0.2"]))
        #expect(store.connectFailures[tailnet.id] == nil)

        await store.disconnect(tailnet.id)
        #expect(store.statuses[tailnet.id] == .stopped)

        let login = try #require(URL(string: "https://login.tailscale.com/a/1"))
        factory.failure.withLock { $0 = .loginRequired(login) }
        await store.connect(tailnet.id)
        #expect(
            store.connectFailures[tailnet.id]
                == .overlayFailed(network: "Home", reason: .loginRequired(login)))
    }
}

@MainActor
@Suite("Overlay Network sign-in")
struct OverlayNetworkSignInTests {
    private func makeRuntime(
        _ factory: FakeNodeFactory,
        secrets: any SecretStore = VolatileSecretStore(),
        stateRoot: URL = temporaryStateRoot()
    ) -> OverlayNetworkRuntime {
        OverlayNetworkRuntime(secrets: secrets, stateRoot: stateRoot, makeNode: factory.make)
    }

    private func makeDefaults() throws -> (UserDefaults, cleanup: () -> Void) {
        let suite = "overlay-network-sign-in-\(UUID())"
        let defaults = try #require(UserDefaults(suiteName: suite))
        return (defaults, { defaults.removePersistentDomain(forName: suite) })
    }

    @Test func firstSignInReturnsTheLoginAndLaterReconnectUsesTheSavedSession() async throws {
        let factory = FakeNodeFactory()
        let login = try #require(URL(string: "https://login.tailscale.com/a/sign-in"))
        factory.failure.withLock { $0 = .loginRequired(login) }
        let store = OverlayNetworkStore(volatileNetworks: [tailnet], runtime: makeRuntime(factory))

        #expect(store.primaryAction(for: tailnet) == .signIn)
        #expect(await store.signIn(tailnet.id) == login)
        #expect(store.primaryAction(for: tailnet) == .signIn)

        let node = try #require(factory.built.first)
        node.state.withLock { $0.status = .online(addresses: ["100.64.0.2"]) }
        await store.refreshStatus(tailnet.id)
        #expect(store.primaryAction(for: tailnet) == .disconnect)
        #expect(store.connectFailures[tailnet.id] == nil)

        await store.disconnect(tailnet.id)
        #expect(store.primaryAction(for: tailnet) == .connect)
        factory.failure.withLock { $0 = nil }
        await store.connect(tailnet.id)
        #expect(store.primaryAction(for: tailnet) == .disconnect)
        #expect(factory.built.count == 2)
    }

    @Test func returningFromBrowserRestartsASuspendedSignInOnlyOnce() async throws {
        let factory = FakeNodeFactory()
        let login = try #require(URL(string: "https://login.tailscale.com/a/browser-return"))
        factory.failure.withLock { $0 = .loginRequired(login) }
        let runtime = makeRuntime(factory)
        let store = OverlayNetworkStore(volatileNetworks: [tailnet], runtime: runtime)
        #expect(await store.signIn(tailnet.id) == login)

        await runtime.suspend()
        factory.failure.withLock { $0 = nil }
        await store.resumePendingSignIns()
        #expect(store.primaryAction(for: tailnet) == .disconnect)
        #expect(factory.built.count == 2)

        // The browser-return intent must not become a general auto-connect
        // policy. The node that came up is kept across the suspension, and
        // nothing new is built for it.
        await runtime.suspend()
        await store.resumePendingSignIns()
        #expect(factory.built.count == 2)
        #expect(await runtime.activeNetworkIDs == [tailnet.id])
    }

    @Test func suspensionCancelsABlockingBrowserReturnWithoutWaitingForItsTimeout() async throws {
        let factory = BlockingNodeFactory()
        factory.hang.withLock { $0 = nil }
        let login = try #require(URL(string: "https://login.tailscale.com/a/resume-cancelled"))
        factory.failure.withLock { $0 = .loginRequired(login) }
        let runtime = OverlayNetworkRuntime(
            secrets: VolatileSecretStore(), stateRoot: temporaryStateRoot(), makeNode: factory.make)
        let store = OverlayNetworkStore(volatileNetworks: [tailnet], runtime: runtime)
        #expect(await store.signIn(tailnet.id) == login)
        await store.suspend()

        factory.hang.withLock { $0 = .seconds(2) }
        factory.failure.withLock { $0 = nil }
        store.resumeBrowserSignInAfterActivation()
        let restarted = await eventually {
            factory.built.count == 2 && factory.built.last?.state.withLock { $0.starts > 0 } == true
        }
        #expect(restarted)
        #expect(store.primaryAction(for: tailnet) == .connecting)

        let suspending = ContinuousClock.now
        await store.suspend()
        #expect(ContinuousClock.now - suspending < .milliseconds(800))
        let settled = await eventually { !store.connecting.contains(tailnet.id) }
        #expect(settled)
        #expect(store.connectFailures[tailnet.id] == nil)
        #expect(await runtime.activeNetworkIDs.isEmpty)

        // A second foreground can finish the interrupted browser return.
        factory.hang.withLock { $0 = nil }
        await store.resumePendingSignIns()
        #expect(factory.built.count == 3)
        #expect(store.primaryAction(for: tailnet) == .disconnect)

        // Signed in and up: the node is kept, and nothing new is built.
        await store.suspend()
        await store.resumePendingSignIns()
        #expect(factory.built.count == 3)
        #expect(await runtime.activeNetworkIDs == [tailnet.id])
    }

}

@Suite("Overlay Network runtime")
struct OverlayNetworkRuntimeTests {
    @Test func dialsShareOneNodePerNetwork() async throws {
        let factory = FakeNodeFactory()
        let secrets = VolatileSecretStore()
        try secrets.write(
            Data("tskey-auth-1".utf8),
            account: "overlay-tailscale-authkey-\(tailnet.id.uuidString)")
        let root = temporaryStateRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let runtime = OverlayNetworkRuntime(secrets: secrets, stateRoot: root, makeNode: factory.make)
        runtime.publish([.init(network: tailnet, revision: 0)])

        let route = runtime.route(for: tailnet.id)
        _ = try await route.dial("box.tailnet.ts.net", 22, .seconds(5))
        _ = try await route.dial("100.64.0.9", 2222, .seconds(5))

        let node = try #require(factory.built.first)
        #expect(factory.built.count == 1)
        #expect(node.state.withLock { $0.dials } == ["box.tailnet.ts.net:22", "100.64.0.9:2222"])
        guard case .tailscale(let configuration) = node.spec else {
            Issue.record("Expected a Tailscale node")
            return
        }
        #expect(configuration.authKey == "tskey-auth-1")
        #expect(configuration.hostname == "heeler")
        #expect(configuration.stateDirectory.lastPathComponent == tailnet.id.uuidString)
        let values = try configuration.stateDirectory.resourceValues(forKeys: [.isExcludedFromBackupKey])
        #expect(values.isExcludedFromBackup == true)
    }

    @Test func aResavedNetworkStopsItsNodeAndTheNextDialRebuildsIt() async throws {
        let factory = FakeNodeFactory()
        let runtime = OverlayNetworkRuntime(
            secrets: VolatileSecretStore(), stateRoot: temporaryStateRoot(),
            makeNode: factory.make)
        let zeroTier = OverlayNetwork(name: "ZT", settings: .zerotier(networkID: "8056c2e21c000001"))
        runtime.publish([.init(network: zeroTier, revision: 0)])
        _ = try await runtime.dial(networkID: zeroTier.id, host: "10.0.0.2", port: 22, timeout: .seconds(1))

        runtime.publish([.init(network: zeroTier, revision: 1)])
        await runtime.reconcile()
        #expect(await runtime.activeNetworkIDs.isEmpty)
        #expect(factory.built.first?.state.withLock { $0.stops } == 1)

        _ = try await runtime.dial(networkID: zeroTier.id, host: "10.0.0.2", port: 22, timeout: .seconds(1))
        #expect(factory.built.count == 2)
    }

    @Test func aRemovedNetworkFailsAsNotConfigured() async throws {
        let factory = FakeNodeFactory()
        let root = temporaryStateRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let runtime = OverlayNetworkRuntime(
            secrets: VolatileSecretStore(), stateRoot: root, makeNode: factory.make)
        runtime.publish([.init(network: tailnet, revision: 0)])
        let route = runtime.route(for: tailnet.id)
        _ = try await route.dial("box", 22, .seconds(1))
        let stateDirectory = root.appendingPathComponent(tailnet.id.uuidString)
        #expect(FileManager.default.fileExists(atPath: stateDirectory.path))

        runtime.publish([])
        await runtime.reconcile()

        #expect(factory.built.first?.state.withLock { $0.stops } == 1)
        #expect(!FileManager.default.fileExists(atPath: stateDirectory.path))
        await #expect(
            throws: TransportError.overlayFailed(network: "Overlay network", reason: .notConfigured)
        ) {
            _ = try await route.dial("box", 22, .seconds(1))
        }
    }

    @Test func nodeFailuresMapIntoTheTransportTaxonomy() async throws {
        let cases: [(OverlayError, TransportError)] = [
            (.dialFailed("refused"), .overlayFailed(network: "Home", reason: .unreachable("refused"))),
            (.startFailed("bad key"), .overlayFailed(network: "Home", reason: .notReady("bad key"))),
            (.timedOut, .overlayFailed(network: "Home", reason: .timedOut)),
            (.invalidConfiguration("x"), .overlayFailed(network: "Home", reason: .misconfigured("x"))),
            (.invalidDestination("x"), .overlayFailed(network: "Home", reason: .invalidDestination("x"))),
            (.cancelled, .cancelled),
        ]
        for (nodeError, expected) in cases {
            let factory = FakeNodeFactory()
            factory.failure.withLock { $0 = nodeError }
            let runtime = OverlayNetworkRuntime(
                secrets: VolatileSecretStore(), stateRoot: temporaryStateRoot(), makeNode: factory.make)
            runtime.publish([.init(network: tailnet, revision: 0)])
            await #expect(throws: expected) {
                _ = try await runtime.dial(
                    networkID: tailnet.id, host: "box", port: 22, timeout: .seconds(1))
            }
        }
    }

    @Test func zeroTierIdentityIsReadAndAGeneratedOneIsSaved() async throws {
        let secrets = VolatileSecretStore()
        let factory = FakeNodeFactory()
        let runtime = OverlayNetworkRuntime(secrets: secrets, stateRoot: temporaryStateRoot(), makeNode: factory.make)
        let zeroTier = OverlayNetwork(name: "ZT", settings: .zerotier(networkID: "8056C2E21C000001"))
        runtime.publish([.init(network: zeroTier, revision: 0)])

        try await runtime.start(networkID: zeroTier.id, timeout: .seconds(1))
        let node = try #require(factory.built.first)
        #expect(
            node.spec
                == .zerotier(ZeroTierConfiguration(networkID: 0x8056_c2e2_1c00_0001, identity: nil)))

        let firstCallback = factory.identityCallbacks.withLock { $0.first }
        let callback = try #require(firstCallback)
        callback(Data("minted".utf8))
        #expect(
            try secrets.read(account: OverlaySecretAccount.zeroTierIdentity) == Data("minted".utf8))
    }

    /// Only Tailscale was measured across a real freeze: every other kind
    /// stops on suspension as before.
    @Test func suspensionKeepsATailscaleNodeAndStopsTheOthers() async throws {
        let factory = FakeNodeFactory()
        let zeroTier = OverlayNetwork(name: "ZT", settings: .zerotier(networkID: "8056c2e21c000001"))
        let runtime = OverlayNetworkRuntime(
            secrets: VolatileSecretStore(), stateRoot: temporaryStateRoot(), makeNode: factory.make)
        runtime.publish([.init(network: tailnet, revision: 0), .init(network: zeroTier, revision: 0)])
        try await runtime.start(networkID: tailnet.id, timeout: .seconds(1))
        try await runtime.start(networkID: zeroTier.id, timeout: .seconds(1))

        await runtime.suspend()

        // The ZeroTier node stops; the Tailscale node that came up is kept,
        // and the next dial goes through it instead of a new one.
        let stops = factory.built.map { node in (node.kind, node.state.withLock { $0.stops }) }
        #expect(stops.allSatisfy { kind, stops in stops == (kind == .tailscale ? 0 : 1) })
        #expect(await runtime.status(networkID: tailnet.id) != .stopped)
        _ = try await runtime.dial(networkID: tailnet.id, host: "box", port: 22, timeout: .seconds(1))
        #expect(factory.built.count == 2)
    }
}

@Suite("Overlay Network runtime lifecycle")
struct OverlayNetworkRuntimeLifecycleTests {
    private let zeroTier = OverlayNetwork(
        name: "ZT", settings: .zerotier(networkID: "8056c2e21c000001"))

    @Test func aReplacementWaitsForItsPredecessorToStop() async throws {
        let factory = FakeNodeFactory(stopDelay: .milliseconds(200))
        let runtime = OverlayNetworkRuntime(
            secrets: VolatileSecretStore(), stateRoot: temporaryStateRoot(), makeNode: factory.make)
        runtime.publish([.init(network: zeroTier)])
        _ = try await runtime.dial(networkID: zeroTier.id, host: "box", port: 22, timeout: .seconds(1))

        runtime.publish([.init(network: zeroTier, revision: 1)])
        async let reconciled: Void = runtime.reconcile()
        async let dialled = runtime.dial(
            networkID: zeroTier.id, host: "box", port: 22, timeout: .seconds(1))
        _ = try await dialled
        await reconciled

        #expect(factory.built.count == 2)
        #expect(
            factory.events.all
                == ["n0.dial", "n0.stop.begin", "n0.stop.end", "n1.dial"])
    }

    @Test func aDialDuringAnExplicitStopWaitsForIt() async throws {
        let factory = FakeNodeFactory(stopDelay: .milliseconds(200))
        let runtime = OverlayNetworkRuntime(
            secrets: VolatileSecretStore(), stateRoot: temporaryStateRoot(), makeNode: factory.make)
        runtime.publish([.init(network: zeroTier)])
        _ = try await runtime.dial(networkID: zeroTier.id, host: "box", port: 22, timeout: .seconds(1))

        async let stopped: Void = runtime.stop(networkID: zeroTier.id)
        try await Task.sleep(for: .milliseconds(20))
        async let dialled = runtime.dial(
            networkID: zeroTier.id, host: "box", port: 22, timeout: .seconds(1))
        _ = try await dialled
        await stopped

        #expect(
            factory.events.all
                == ["n0.dial", "n0.stop.begin", "n0.stop.end", "n1.dial"])
    }

    @Test func easyTierNetworksRunSideBySideUnderTheirOwnKeys() async throws {
        let secrets = VolatileSecretStore()
        let first = OverlayNetwork(
            name: "A", settings: .easytier(networkName: "a", peers: ["tcp://p:1"], hostname: "h"))
        let second = OverlayNetwork(
            name: "B", settings: .easytier(networkName: "b", peers: ["tcp://p:1"], hostname: "h"))
        let server = OverlayNetwork(
            name: "C",
            settings: .easytierConfigServer(
                server: "udp://console.lab:22020", machineID: UUID(), hostname: "h"))
        for network in [first, second] {
            let account = try #require(OverlaySecretAccount.secret(for: network))
            try secrets.write(Data("s".utf8), account: account)
        }
        try secrets.write(
            Data("udp://console.lab:22020/alice".utf8),
            account: try #require(OverlaySecretAccount.secret(for: server)))
        let factory = FakeNodeFactory()
        let runtime = OverlayNetworkRuntime(
            secrets: secrets, stateRoot: temporaryStateRoot(), makeNode: factory.make)
        runtime.publish([
            .init(network: first), .init(network: second, revision: 3), .init(network: server),
        ])
        // Hosts on each network (their routes), the same address on two of
        // them: each dial goes through its own network's node.
        for (network, host) in [(first, "10.0.0.2"), (second, "10.0.0.2"), (server, "10.0.0.9")] {
            let route = runtime.route(for: network.id)
            #expect(route.networkName == network.name)
            _ = try await route.dial(host, 22, .seconds(1))
        }
        #expect(await runtime.activeNetworkIDs == [first.id, second.id, server.id])
        let nodes = factory.built
        #expect(nodes.count == 3)
        // Every node runs under its network's id as the instance key.
        let keys = nodes.compactMap { node -> String? in
            guard case .easytier(let configuration) = node.spec else { return nil }
            return configuration.instanceKey
        }
        #expect(keys == [first.id.uuidString, second.id.uuidString, server.id.uuidString])
        #expect(nodes.map { $0.state.withLock { $0.dials } } == [["10.0.0.2:22"], ["10.0.0.2:22"], ["10.0.0.9:22"]])
        #expect(nodes.allSatisfy { $0.state.withLock { $0.stops } == 0 })

        // Each stops on its own.
        await runtime.stop(networkID: first.id)
        #expect(nodes[0].state.withLock { $0.stops } == 1)
        #expect(await runtime.status(networkID: first.id) == .stopped)
        #expect(await runtime.activeNetworkIDs == [second.id, server.id])
        _ = try await runtime.dial(networkID: second.id, host: "10.0.0.2", port: 22, timeout: .seconds(1))
        #expect(factory.built.count == 3)
        #expect(nodes[1].state.withLock { $0.dials.count } == 2)

        // A re-saved network is rebuilt alone, at its new revision.
        runtime.publish([
            .init(network: first), .init(network: second, revision: 4), .init(network: server),
        ])
        await runtime.reconcile()
        #expect(nodes[1].state.withLock { $0.stops } == 1)
        #expect(nodes[2].state.withLock { $0.stops } == 0)
        _ = try await runtime.dial(networkID: second.id, host: "10.0.0.2", port: 22, timeout: .seconds(1))
        #expect(factory.built.count == 4)

        // Suspension stops every one of them.
        await runtime.suspend()
        #expect(await runtime.activeNetworkIDs.isEmpty)
        #expect(factory.built.allSatisfy { $0.state.withLock { $0.stops } == 1 })
    }

    @Test func startFailuresRetryUntilTheLimitThenStop() async throws {
        let factory = FakeNodeFactory()
        factory.failure.withLock { $0 = .startFailed("ACCESS_DENIED") }
        let runtime = OverlayNetworkRuntime(
            secrets: VolatileSecretStore(), stateRoot: temporaryStateRoot(), makeNode: factory.make)
        runtime.publish([.init(network: zeroTier)])

        func dialFailure() async -> TransportError? {
            do {
                _ = try await runtime.dial(
                    networkID: zeroTier.id, host: "box", port: 22, timeout: .seconds(1))
                return nil
            } catch {
                return error as? TransportError
            }
        }
        for _ in 1..<OverlayNetworkRuntime.startFailureLimit {
            let failure = await dialFailure()
            #expect(failure == .overlayFailed(network: "ZT", reason: .notReady("ACCESS_DENIED")))
            #expect(failure?.isRetryable == true)
        }
        let last = await dialFailure()
        #expect(last == .overlayFailed(network: "ZT", reason: .startFailed("ACCESS_DENIED")))
        #expect(last?.isRetryable == false)

        // An explicit Connect starts a fresh run of retries.
        await #expect(
            throws: TransportError.overlayFailed(network: "ZT", reason: .notReady("ACCESS_DENIED"))
        ) {
            try await runtime.start(networkID: zeroTier.id, timeout: .seconds(1))
        }
    }

    @Test func aSignInLinkThatIsNotHTTPSIsRefused() async throws {
        let factory = FakeNodeFactory()
        let insecure = try #require(URL(string: "http://login.example/a/1"))
        factory.failure.withLock { $0 = .loginRequired(insecure) }
        let runtime = OverlayNetworkRuntime(
            secrets: VolatileSecretStore(), stateRoot: temporaryStateRoot(), makeNode: factory.make)
        runtime.publish([.init(network: tailnet)])

        await #expect(
            throws: TransportError.overlayFailed(
                network: "Home",
                reason: .misconfigured("The coordination server sent a sign-in link that is not https"))
        ) {
            try await runtime.start(networkID: tailnet.id, timeout: .seconds(1))
        }
    }

}

/// The overlay route as `HeelerSSHTransport` uses it, with no SSH server:
/// failures must surface unwrapped and every dialled stream released once.
@Suite("Overlay route in the SSH transport")
struct OverlayTransportRouteTests {
    private static func settings(jump: SSHJumpSettings?, overlay: OverlayRoute) -> SSHTransportSettings {
        var settings = SSHTransportSettings(
            host: "100.64.0.7",
            port: 22,
            username: "dev",
            credentials: .password("x"),
            hostKeyPolicy: HostKeyPolicy(knownHosts: InMemoryKnownHostsStore()) { _ in false },
            socket: .defaultSession,
            jump: jump,
            overlay: overlay)
        settings.requestTimeout = .seconds(3)
        return settings
    }

    @Test func everyDialledStreamIsReleasedExactlyOnce() async throws {
        let releases = Mutex<[Int]>([])
        let route = OverlayRoute(networkName: "Home") { _, _, _ in
            var descriptors: [Int32] = [-1, -1]
            guard socketpair(AF_UNIX, SOCK_STREAM, 0, &descriptors) == 0 else {
                throw TransportError.channelFailed(detail: "socketpair")
            }
            // The peer hangs up at once, so the handshake fails after the
            // stream was handed over.
            close(descriptors[1])
            let index = releases.withLock { releases in
                releases.append(0)
                return releases.count - 1
            }
            return OverlayStream(descriptor: descriptors[0]) {
                releases.withLock { $0[index] += 1 }
            }
        }

        await #expect(throws: TransportError.self) {
            _ = try await HeelerSSHTransport.connect(settings: Self.settings(jump: nil, overlay: route))
        }

        let counts = releases.withLock { $0 }
        #expect(!counts.isEmpty)
        #expect(counts.allSatisfy { $0 == 1 })
    }
}

private let zeroTierLab = OverlayNetwork(
    name: "ZT", settings: .zerotier(networkID: "8056c2e21c000001"))

/// A minimal ZeroTier World blob of `type` (1 planet, 127 moon).
private func zeroTierWorld(type: UInt8 = 1, size: Int = 200, marker: UInt8 = 0) -> Data {
    var data = Data(repeating: marker, count: size)
    data[0] = type
    return data
}

/// A ZeroTier `identity.secret` whose address field is `nodeID`.
private func zeroTierIdentity(_ nodeID: String) -> Data {
    Data("\(nodeID):0:public:private".utf8)
}

/// Counts generator calls and hands out fixed identities.
private final class IdentityGenerator: Sendable {
    let calls = Mutex(0)
    let failure: OverlayError?
    /// Blocks the calling thread like libzt's key derivation.
    let delay: TimeInterval

    init(failure: OverlayError? = nil, delay: TimeInterval = 0) {
        self.failure = failure
        self.delay = delay
    }

    var generate: @Sendable () throws -> Data {
        {
            self.calls.withLock { $0 += 1 }
            if self.delay > 0 { Thread.sleep(forTimeInterval: self.delay) }
            if let failure = self.failure { throw failure }
            return zeroTierIdentity("a1b2c3d4e5")
        }
    }

    var count: Int { calls.withLock { $0 } }
}

@Suite("Overlay Network runtime configuration")
struct OverlayNetworkRuntimeConfigurationTests {
    @Test func zeroTierNodesGetTheirOwnPlanetAndMoons() async throws {
        let factory = FakeNodeFactory()
        let runtime = OverlayNetworkRuntime(
            secrets: VolatileSecretStore(), stateRoot: temporaryStateRoot(), makeNode: factory.make)
        let planet = zeroTierWorld(size: 300, marker: 7)
        let moon = ZeroTierMoon(worldID: 0xab_cdef_0123, seed: 0xab_cdef_0123)
        let network = OverlayNetwork(
            name: "ZT",
            settings: .zerotier(networkID: "8056c2e21c000001", moons: [moon], planet: planet))
        let official = OverlayNetwork(name: "Official", settings: .zerotier(networkID: "8056c2e21c000002"))
        runtime.publish([.init(network: network), .init(network: official)])

        try await runtime.start(networkID: network.id, timeout: .seconds(1))
        try await runtime.start(networkID: official.id, timeout: .seconds(1))

        #expect(
            factory.built.first?.spec
                == .zerotier(
                    ZeroTierConfiguration(
                        networkID: 0x8056_c2e2_1c00_0001, identity: nil, roots: planet,
                        moons: [moon])))
        // A network without a planet of its own uses ZeroTier's, side by side.
        #expect(
            factory.built.last?.spec
                == .zerotier(ZeroTierConfiguration(networkID: 0x8056_c2e2_1c00_0002, identity: nil)))
    }

    @Test func easyTierNodesGetTheFixedAddress() async throws {
        let secrets = VolatileSecretStore()
        let network = OverlayNetwork(
            name: "ET",
            settings: .easytier(
                networkName: "lab", peers: ["tcp://p:1"], hostname: "h", ipv4: "10.144.144.7/24"))
        try secrets.write(Data("s".utf8), account: try #require(OverlaySecretAccount.secret(for: network)))
        let factory = FakeNodeFactory()
        let runtime = OverlayNetworkRuntime(
            secrets: secrets, stateRoot: temporaryStateRoot(), makeNode: factory.make)
        runtime.publish([.init(network: network)])

        try await runtime.start(networkID: network.id, timeout: .seconds(1))

        guard case .easytier(let configuration) = factory.built.first?.spec else {
            Issue.record("Expected an EasyTier node")
            return
        }
        guard case .manual(_, _, _, let ipv4) = configuration.source else {
            Issue.record("Expected a manual EasyTier network")
            return
        }
        #expect(ipv4 == "10.144.144.7/24")
    }

}

/// What a network's state directory holds after Sign Out: only the
/// signed-out marker, never tsnet's login.
private func stateContents(_ root: URL, _ id: UUID) -> [String] {
    (try? FileManager.default.contentsOfDirectory(
        atPath: root.appendingPathComponent(id.uuidString).path)) ?? []
}

@Suite("Overlay Network Tailscale sign-out")
struct OverlayNetworkLogoutTests {
    @Test func signingOutARunningNodeDiscardsItAndItsLogin() async throws {
        let root = temporaryStateRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let factory = FakeNodeFactory()
        let runtime = OverlayNetworkRuntime(
            secrets: VolatileSecretStore(), stateRoot: root, makeNode: factory.make)
        runtime.publish([.init(network: tailnet, revision: 3)])
        try await runtime.start(networkID: tailnet.id, timeout: .seconds(1))
        let login = root.appendingPathComponent(tailnet.id.uuidString)
            .appendingPathComponent("tailscaled.state")
        try Data("logged in".utf8).write(to: login)

        try await runtime.logout(networkID: tailnet.id, timeout: .seconds(1))

        let node = try #require(factory.built.first)
        #expect(node.state.withLock { $0.logouts } == 1)
        #expect(await runtime.activeNetworkIDs.isEmpty)
        #expect(await runtime.status(networkID: tailnet.id) == .stopped)
        #expect(!FileManager.default.fileExists(atPath: login.path))
        #expect(stateContents(root, tailnet.id) == [".heeler-signed-out"])

        // The next Connect builds a fresh node on clean state.
        try await runtime.start(networkID: tailnet.id, timeout: .seconds(1))
        #expect(factory.built.count == 2)
    }

}

@Suite("Overlay Network sign-out and identity lifecycle")
struct OverlayNetworkSignedOutTests {
    @Test func aSignedOutNetworkRefusesDialsUntilConnectedFromSettings() async throws {
        let root = temporaryStateRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let secrets = VolatileSecretStore()
        try secrets.write(
            Data("tskey-auth-1".utf8), account: "overlay-tailscale-authkey-\(tailnet.id.uuidString)")
        let factory = FakeNodeFactory()
        let runtime = OverlayNetworkRuntime(secrets: secrets, stateRoot: root, makeNode: factory.make)
        runtime.publish([.init(network: tailnet)])
        try await runtime.start(networkID: tailnet.id, timeout: .seconds(1))

        try await runtime.logout(networkID: tailnet.id, timeout: .seconds(1))

        let signedOut = TransportError.overlayFailed(network: "Home", reason: .signedOut)
        #expect(!signedOut.isRetryable)
        await #expect(throws: signedOut) {
            _ = try await runtime.dial(networkID: tailnet.id, host: "box", port: 22, timeout: .seconds(1))
        }
        #expect(factory.built.count == 1)

        // A relaunch remembers it.
        let relaunched = OverlayNetworkRuntime(secrets: secrets, stateRoot: root, makeNode: factory.make)
        relaunched.publish([.init(network: tailnet)])
        #expect(await relaunched.isSignedOut(tailnet.id))
        await #expect(throws: signedOut) {
            _ = try await relaunched.dial(networkID: tailnet.id, host: "box", port: 22, timeout: .seconds(1))
        }

        // Connect in Settings is the way back.
        try await relaunched.start(networkID: tailnet.id, timeout: .seconds(1))
        #expect(!(await relaunched.isSignedOut(tailnet.id)))
        _ = try await relaunched.dial(networkID: tailnet.id, host: "box", port: 22, timeout: .seconds(1))
        #expect(factory.built.count == 2)
    }

}

private let officialServer = "udp://config-server.easytier.cn:22020"

/// Stands in for the package's rules: a bare name is the official server's.
private let testNormalizer = OverlayNetworkDraft.ConfigServerNormalizer { text in
    if text.allSatisfy({ $0.isLetter || $0.isNumber }) { return "\(officialServer)/\(text)" }
    return text.hasPrefix("udp://") || text.hasPrefix("tcp://") ? text : nil
}

@Suite("Overlay Network EasyTier config server")
struct OverlayNetworkConfigServerTests {
    private let machineID: UUID
    private let configured: OverlayNetwork

    init() {
        let machineID = UUID()
        self.machineID = machineID
        configured = OverlayNetwork(
            name: "Console",
            settings: .easytierConfigServer(
                server: officialServer, machineID: machineID, hostname: "phone"))
    }

    @MainActor
    @Test func theStoreKeepsTheURLInTheKeychainAndResetsTheMachineID() async throws {
        let suite = "overlay-network-store-\(UUID())"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let secrets = VolatileSecretStore()
        let factory = FakeNodeFactory()
        let runtime = OverlayNetworkRuntime(
            secrets: secrets, stateRoot: temporaryStateRoot(), makeNode: factory.make)
        let store = OverlayNetworkStore(defaults: defaults, secrets: secrets, runtime: runtime)
        let manual = OverlayNetwork(
            id: configured.id, name: "Console",
            settings: .easytier(networkName: "lab", peers: ["tcp://p:1"], hostname: "phone"))
        try store.add(manual, secret: "s")

        // Switching the source moves the secret to the config server's account.
        try store.update(configured, secret: "\(officialServer)/alice")
        #expect(store.secretText(for: configured) == "\(officialServer)/alice")
        #expect(
            try secrets.read(account: "overlay-easytier-secret-\(configured.id.uuidString)") == nil)
        let defaultsText = String(
            decoding: try #require(defaults.data(forKey: "overlayNetworks")), as: UTF8.self)
        #expect(!defaultsText.contains("alice"))

        await store.connect(configured.id)
        guard case .easytier(let configuration) = factory.built.last?.spec else {
            Issue.record("Expected an EasyTier node")
            return
        }
        #expect(
            configuration
                == EasyTierConfiguration(
                    source: .configServer(
                        EasyTierConfigServer(url: "\(officialServer)/alice", machineID: machineID)),
                    hostname: "phone", instanceKey: configured.id.uuidString))

        let newID = UUID()
        try store.resetMachineID(configured.id, to: newID)
        await runtime.reconcile()
        await store.connect(configured.id)
        #expect(factory.built.count == 2)
        guard
            case .easytier(let rebuilt) = factory.built.last?.spec,
            case .configServer(let server) = rebuilt.source
        else {
            Issue.record("Expected a config-server node")
            return
        }
        #expect(server.machineID == newID)
        #expect(server.requireEncryption)

        // Turning required encryption off is a settings change: a new
        // revision, a rebuilt node, and a machine ID reset keeps it off.
        let open = OverlayNetwork(
            id: configured.id, name: "Console",
            settings: .easytierConfigServer(
                server: officialServer, machineID: newID, hostname: "phone", requireEncryption: false))
        try store.update(open)
        await runtime.reconcile()
        await store.connect(configured.id)
        #expect(factory.built.count == 3)
        guard
            case .easytier(let reopened) = factory.built.last?.spec,
            case .configServer(let openServer) = reopened.source
        else {
            Issue.record("Expected a config-server node")
            return
        }
        #expect(!openServer.requireEncryption)
        try store.resetMachineID(configured.id)
        guard case .easytierConfigServer(_, _, _, let stillOpen) = store.network(id: configured.id)?.settings
        else {
            Issue.record("Expected a config-server network")
            return
        }
        #expect(!stillOpen)
    }

}

// MARK: Cancelling while connecting

/// A node whose native work ignores cancellation for `hang`, as a blocking
/// tsnet, libzt or EasyTier call does, and whose dial then hands back a
/// real descriptor.
private final class BlockingOverlayNode: OverlayNode, Sendable {
    struct State {
        var hang: Duration?
        var failure: OverlayError?
        var starts = 0
        var stops = 0
        var online = false
        var lateDescriptor: Int32?
        var releases = 0
    }

    let kind: OverlayKind
    let state: Mutex<State>

    init(kind: OverlayKind, hang: Duration?, failure: OverlayError? = nil) {
        self.kind = kind
        state = Mutex(State(hang: hang, failure: failure))
    }

    /// Sleeps in a task of its own, so cancelling the caller does not end it.
    private func block() async {
        guard let hang = state.withLock({ $0.hang }) else { return }
        await Task.detached { try? await Task.sleep(for: hang) }.value
    }

    func start(timeout: Duration) async throws {
        state.withLock { $0.starts += 1 }
        await block()
        if let failure = state.withLock({ $0.failure }) { throw failure }
        state.withLock { $0.online = true }
    }

    func dial(host: String, port: UInt16, timeout: Duration) async throws -> OverlayDialedStream {
        try await start(timeout: timeout)
        var pair: [Int32] = [-1, -1]
        guard socketpair(AF_UNIX, SOCK_STREAM, 0, &pair) == 0 else {
            throw OverlayError.dialFailed("socketpair")
        }
        Darwin.close(pair[1])
        state.withLock { $0.lateDescriptor = pair[0] }
        return OverlayDialedStream(descriptor: pair[0]) {
            self.state.withLock { $0.releases += 1 }
        }
    }

    func status() async -> OverlayNodeStatus {
        state.withLock { $0.online } ? .online(addresses: ["100.64.0.2"]) : .starting
    }

    func stop() async {
        state.withLock {
            $0.stops += 1
            $0.online = false
        }
    }

    func details() async -> OverlayNodeDetails { OverlayNodeDetails() }
    func logout(timeout: Duration) async throws {}
}

private final class BlockingNodeFactory: Sendable {
    let nodes = Mutex<[BlockingOverlayNode]>([])
    /// Applied to each node as it is built.
    let hang = Mutex<Duration?>(.seconds(2))
    let failure = Mutex<OverlayError?>(nil)

    var make: OverlayNetworkRuntime.NodeFactory {
        { spec, _ in
            let kind: OverlayKind =
                switch spec {
                case .tailscale: .tailscale
                case .zerotier: .zerotier
                case .easytier: .easytier
                case .tailcat: .tailcat
                }
            let node = BlockingOverlayNode(
                kind: kind, hang: self.hang.withLock { $0 },
                failure: self.failure.withLock { $0 })
            self.nodes.withLock { $0.append(node) }
            return node
        }
    }

    var built: [BlockingOverlayNode] { nodes.withLock { $0 } }
}

/// Polls `condition` for up to two seconds.
private func eventually(
    isolation: isolated (any Actor)? = #isolation, _ condition: () async -> Bool
) async -> Bool {
    for _ in 0..<200 {
        if await condition() { return true }
        try? await Task.sleep(for: .milliseconds(10))
    }
    return await condition()
}

/// Tailscale nodes kept across an app suspension, each on trial for its first
/// dial after the return. A Simulator
/// never freezes a node, so these pin the runtime's handling of a kept node
/// that works, hangs or fails, not what a real freeze does to one.
@MainActor
@Suite("Overlay Network kept nodes")
struct OverlayNetworkKeptNodeTests {
    private func makeRuntime(
        _ make: @escaping OverlayNetworkRuntime.NodeFactory,
        suspectDialTimeout: Duration = OverlayNetworkRuntime.suspectDialTimeout,
        keptNodeMaxAge: Duration = OverlayNetworkRuntime.keptNodeMaxAge
    ) -> OverlayNetworkRuntime {
        OverlayNetworkRuntime(
            secrets: VolatileSecretStore(), stateRoot: temporaryStateRoot(), makeNode: make,
            suspectDialTimeout: suspectDialTimeout, keptNodeMaxAge: keptNodeMaxAge)
    }

    /// A kept node whose calls never come back, as a frozen native call
    /// would not: a node that works again is built for new ones.
    private func hangingKeptNode(
        suspectDialTimeout: Duration
    ) async -> (BlockingNodeFactory, OverlayNetworkRuntime, OverlayNetworkStore) {
        let factory = BlockingNodeFactory()
        factory.hang.withLock { $0 = nil }
        let runtime = makeRuntime(factory.make, suspectDialTimeout: suspectDialTimeout)
        let store = OverlayNetworkStore(volatileNetworks: [tailnet], runtime: runtime)
        await store.connect(tailnet.id)
        await store.suspend()
        factory.built.first?.state.withLock { $0.hang = .seconds(20) }
        return (factory, runtime, store)
    }

    /// A Tailscale node that has come up stays up across an app suspension,
    /// and a dial that works on it afterwards leaves it trusted.
    @Test func suspensionKeepingNodesLeavesARunningNodeUp() async throws {
        let factory = FakeNodeFactory()
        let runtime = makeRuntime(factory.make)
        let store = OverlayNetworkStore(volatileNetworks: [tailnet], runtime: runtime)
        await store.connect(tailnet.id)
        #expect(await runtime.activeNetworkIDs == [tailnet.id])

        await store.suspend()

        #expect(await runtime.activeNetworkIDs == [tailnet.id])
        #expect(factory.built.first?.state.withLock { $0.stops } == 0)

        _ = try await runtime.dial(
            networkID: tailnet.id, host: "box.tailnet.ts.net", port: 22, timeout: .seconds(5))
        #expect(factory.built.count == 1)

        // Trusted again: a later failure is an ordinary dial failure, and
        // costs the node nothing.
        factory.built.first?.state.withLock { $0.failure = .dialFailed("refused") }
        await #expect(throws: (any Error).self) {
            _ = try await runtime.dial(
                networkID: tailnet.id, host: "box.tailnet.ts.net", port: 22, timeout: .seconds(5))
        }
        #expect(factory.built.count == 1)
        #expect(factory.built.first?.state.withLock { $0.stops } == 0)
    }

    /// A node that was online and now asks for a browser sign-in is mid
    /// sign-in: it stops on suspension, so the browser return restarts it.
    @Test func aNodeThatNeedsToSignInAgainIsNotKept() async throws {
        let factory = FakeNodeFactory()
        let runtime = makeRuntime(factory.make)
        let store = OverlayNetworkStore(volatileNetworks: [tailnet], runtime: runtime)
        await store.connect(tailnet.id)
        let node = try #require(factory.built.first)
        let login = try #require(URL(string: "https://login.tailscale.com/a/again"))
        node.state.withLock { $0.status = .needsLogin(login) }
        #expect(await runtime.status(networkID: tailnet.id) == .needsLogin(login))

        await store.suspend()

        #expect(await runtime.activeNetworkIDs.isEmpty)
        #expect(node.state.withLock { $0.stops } == 1)
    }

    /// A dial that came back asking for a sign-in says the same.
    @Test func aNodeWhoseDialAskedForASignInIsNotKept() async throws {
        let factory = FakeNodeFactory()
        let runtime = makeRuntime(factory.make)
        let store = OverlayNetworkStore(volatileNetworks: [tailnet], runtime: runtime)
        await store.connect(tailnet.id)
        let node = try #require(factory.built.first)
        let login = try #require(URL(string: "https://login.tailscale.com/a/dial"))
        node.state.withLock { $0.failure = .loginRequired(login) }
        await #expect(throws: (any Error).self) {
            _ = try await runtime.dial(
                networkID: tailnet.id, host: "box.tailnet.ts.net", port: 22, timeout: .seconds(1))
        }

        await store.suspend()

        #expect(await runtime.activeNetworkIDs.isEmpty)
        #expect(node.state.withLock { $0.stops } == 1)
    }

    /// A first browser sign-in comes online without a start or dial of the
    /// app's succeeding: the status read that shows it online is enough.
    @Test func aNodeSeenOnlineAfterItsFirstSignInIsKept() async throws {
        let factory = FakeNodeFactory()
        let login = try #require(URL(string: "https://login.tailscale.com/a/first"))
        factory.failure.withLock { $0 = .loginRequired(login) }
        let runtime = makeRuntime(factory.make)
        let store = OverlayNetworkStore(volatileNetworks: [tailnet], runtime: runtime)
        #expect(await store.signIn(tailnet.id) == login)
        let node = try #require(factory.built.first)
        node.state.withLock {
            $0.failure = nil
            $0.status = .online(addresses: ["100.64.0.2"])
        }
        #expect(await runtime.status(networkID: tailnet.id) == .online(addresses: ["100.64.0.2"]))

        await store.suspend()

        #expect(await runtime.activeNetworkIDs == [tailnet.id])
        #expect(node.state.withLock { $0.stops } == 0)
    }

    /// A dial that succeeds on a node already replaced says nothing about
    /// its replacement: one waiting for a sign-in is still not kept.
    @Test func aLateDialOnAReplacedNodeDoesNotMarkItsReplacementOnline() async throws {
        let factory = BlockingNodeFactory()
        factory.hang.withLock { $0 = nil }
        let runtime = makeRuntime(factory.make)
        let store = OverlayNetworkStore(volatileNetworks: [tailnet], runtime: runtime)
        await store.connect(tailnet.id)
        let old = try #require(factory.built.first)
        old.state.withLock { $0.hang = .seconds(2) }
        let startsBefore = old.state.withLock { $0.starts }

        let finished = Mutex(false)
        let late = Task {
            defer { finished.withLock { $0 = true } }
            return try await runtime.dial(
                networkID: tailnet.id, host: "box.tailnet.ts.net", port: 22, timeout: .seconds(10))
        }
        // The old dial is inside the old node before anything replaces it.
        let entered = await eventually { old.state.withLock { $0.starts } == startsBefore + 1 }
        #expect(entered)
        // The path changes: the old node goes, and its replacement asks for
        // a sign-in.
        await runtime.handleNetworkPathChange()
        let login = try #require(URL(string: "https://login.tailscale.com/a/replaced"))
        factory.failure.withLock { $0 = .loginRequired(login) }
        await #expect(throws: (any Error).self) {
            try await runtime.start(networkID: tailnet.id, timeout: .seconds(1))
        }
        #expect(factory.built.count == 2)
        // Only now does the old dial come back, and it succeeds.
        #expect(!finished.withLock { $0 })
        let stream = try await late.value
        Darwin.close(stream.descriptor)

        await runtime.suspend()

        #expect(await runtime.activeNetworkIDs.isEmpty)
        #expect(factory.built.last?.state.withLock { $0.stops } == 1)
    }

    /// The constant that turns keeping off restores the old suspension.
    @Test func withKeepingOffSuspensionStopsTheNode() async throws {
        let factory = FakeNodeFactory()
        let runtime = OverlayNetworkRuntime(
            secrets: VolatileSecretStore(), stateRoot: temporaryStateRoot(), makeNode: factory.make,
            keepsTailscaleNodesAcrossSuspension: false)
        let store = OverlayNetworkStore(volatileNetworks: [tailnet], runtime: runtime)
        await store.connect(tailnet.id)

        await store.suspend()

        #expect(await runtime.activeNetworkIDs.isEmpty)
        #expect(factory.built.first?.state.withLock { $0.stops } == 1)
    }

    /// A node kept longer than `keptNodeMaxAge` is not tried at all: it is
    /// rebuilt at once, as a return did when suspension stopped it. The kept
    /// node here would hang a trial for 20 s.
    @Test func aNodeKeptTooLongIsRebuiltWithoutATrial() async throws {
        let factory = BlockingNodeFactory()
        factory.hang.withLock { $0 = nil }
        let runtime = makeRuntime(factory.make, keptNodeMaxAge: .milliseconds(50))
        let store = OverlayNetworkStore(volatileNetworks: [tailnet], runtime: runtime)
        await store.connect(tailnet.id)
        await store.suspend()
        let kept = try #require(factory.built.first)
        kept.state.withLock { $0.hang = .seconds(20) }
        let startsBefore = kept.state.withLock { $0.starts }
        try await Task.sleep(for: .milliseconds(100))

        let started = ContinuousClock.now
        _ = try await runtime.dial(
            networkID: tailnet.id, host: "box.tailnet.ts.net", port: 22, timeout: .seconds(10))

        #expect(ContinuousClock.now - started < .seconds(2))
        #expect(factory.built.count == 2)
        #expect(kept.state.withLock { $0.starts } == startsBefore)
        #expect(kept.state.withLock { $0.stops } == 1)
    }

    /// A node no dial has tried since an earlier suspension has been
    /// unproved since then: suspending again does not make it young.
    @Test func suspendingAgainDoesNotRestartAKeptNodesAge() async throws {
        let factory = FakeNodeFactory()
        let runtime = makeRuntime(factory.make, keptNodeMaxAge: .milliseconds(300))
        let store = OverlayNetworkStore(volatileNetworks: [tailnet], runtime: runtime)
        await store.connect(tailnet.id)
        await store.suspend()
        try await Task.sleep(for: .milliseconds(200))
        await store.suspend()
        try await Task.sleep(for: .milliseconds(200))

        _ = try await runtime.dial(
            networkID: tailnet.id, host: "box.tailnet.ts.net", port: 22, timeout: .seconds(5))

        #expect(factory.built.count == 2)
    }

    /// Signing out takes the node, and its mark with it: the next dial is
    /// refused as signed out, not tried on the old node.
    @Test func signingOutEndsAKeptNodesTrial() async throws {
        let factory = FakeNodeFactory()
        let runtime = makeRuntime(factory.make)
        let store = OverlayNetworkStore(volatileNetworks: [tailnet], runtime: runtime)
        await store.connect(tailnet.id)
        await store.suspend()
        let dialsBefore = factory.built.first?.state.withLock { $0.dials.count }

        try await runtime.logout(networkID: tailnet.id, timeout: .seconds(1))

        await #expect(throws: (any Error).self) {
            _ = try await runtime.dial(
                networkID: tailnet.id, host: "box.tailnet.ts.net", port: 22, timeout: .seconds(1))
        }
        #expect(factory.built.first?.state.withLock { $0.dials.count } == dialsBefore)
    }

    /// A kept node that fails its first dial is retired and the same dial
    /// goes again on a fresh node, inside the caller's timeout.
    @Test func aKeptNodeThatFailsItsFirstDialIsRebuiltForThatDial() async throws {
        let factory = FakeNodeFactory()
        let runtime = makeRuntime(factory.make)
        let store = OverlayNetworkStore(volatileNetworks: [tailnet], runtime: runtime)
        await store.connect(tailnet.id)
        await store.suspend()
        factory.built.first?.state.withLock { $0.failure = .timedOut }

        let started = ContinuousClock.now
        _ = try await runtime.dial(
            networkID: tailnet.id, host: "box.tailnet.ts.net", port: 22, timeout: .seconds(5))

        #expect(ContinuousClock.now - started < .seconds(5))
        #expect(factory.built.count == 2)
        #expect(factory.built.first?.state.withLock { $0.stops } == 1)
        #expect(factory.built.last?.state.withLock { $0.dials } == ["box.tailnet.ts.net:22"])
        #expect(await runtime.activeNetworkIDs == [tailnet.id])
    }

    /// Two Hosts redial through the one kept node at once: it is retired
    /// once, and both end up on the same fresh node.
    @Test func twoDialsOnAFailedKeptNodeRetireItOnce() async throws {
        let factory = FakeNodeFactory(stopDelay: .milliseconds(50))
        let runtime = makeRuntime(factory.make)
        let store = OverlayNetworkStore(volatileNetworks: [tailnet], runtime: runtime)
        await store.connect(tailnet.id)
        await store.suspend()
        factory.built.first?.state.withLock { $0.failure = .timedOut }

        async let one = runtime.dial(
            networkID: tailnet.id, host: "one.tailnet.ts.net", port: 22, timeout: .seconds(5))
        async let two = runtime.dial(
            networkID: tailnet.id, host: "two.tailnet.ts.net", port: 22, timeout: .seconds(5))
        _ = try await (one, two)

        #expect(factory.built.count == 2)
        #expect(factory.built.first?.state.withLock { $0.stops } == 1)
        // Only the trial dial reached the kept node.
        #expect(factory.built.first?.state.withLock { $0.dials.count } == 1)
        #expect(
            Set(factory.built.last?.state.withLock { $0.dials } ?? [])
                == ["one.tailnet.ts.net:22", "two.tailnet.ts.net:22"])
    }

    /// A failure a new node would repeat is no verdict on the kept one.
    @Test func aSignInFailureOnAKeptNodeDoesNotRetireIt() async throws {
        let factory = FakeNodeFactory()
        let runtime = makeRuntime(factory.make)
        let store = OverlayNetworkStore(volatileNetworks: [tailnet], runtime: runtime)
        await store.connect(tailnet.id)
        await store.suspend()
        let login = try #require(URL(string: "https://login.tailscale.com/a/kept"))
        factory.built.first?.state.withLock { $0.failure = .loginRequired(login) }

        await #expect(throws: (any Error).self) {
            _ = try await runtime.dial(
                networkID: tailnet.id, host: "box.tailnet.ts.net", port: 22, timeout: .seconds(5))
        }

        #expect(factory.built.count == 1)
        #expect(factory.built.first?.state.withLock { $0.stops } == 0)
    }

    /// The trial is bounded by the runtime, not by the node honouring the
    /// timeout it was given.
    @Test func aKeptNodeThatHangsIsGivenUpAtTheTrialDeadline() async throws {
        let (factory, runtime, _) = await hangingKeptNode(suspectDialTimeout: .milliseconds(100))

        let started = ContinuousClock.now
        _ = try await runtime.dial(
            networkID: tailnet.id, host: "box.tailnet.ts.net", port: 22, timeout: .seconds(10))

        #expect(ContinuousClock.now - started < .seconds(3))
        #expect(factory.built.count == 2)
        #expect(factory.built.first?.state.withLock { $0.stops } == 1)
    }

    /// A dial with little time left does not sit out another dial's trial.
    @Test func aDialWaitingForATrialKeepsItsOwnDeadline() async throws {
        let (_, runtime, _) = await hangingKeptNode(suspectDialTimeout: .seconds(2))

        async let first = runtime.dial(
            networkID: tailnet.id, host: "one.tailnet.ts.net", port: 22, timeout: .seconds(10))
        try await Task.sleep(for: .milliseconds(50))
        let started = ContinuousClock.now
        await #expect(throws: (any Error).self) {
            _ = try await runtime.dial(
                networkID: tailnet.id, host: "two.tailnet.ts.net", port: 22, timeout: .milliseconds(100))
        }
        #expect(ContinuousClock.now - started < .seconds(1))
        _ = try await first
    }

    /// The trial's own caller is held to its deadline too, and the trial
    /// carries on for the dials behind it.
    @Test func theDialThatStartedATrialKeepsItsOwnDeadline() async throws {
        let (factory, runtime, _) = await hangingKeptNode(suspectDialTimeout: .milliseconds(400))

        let started = ContinuousClock.now
        await #expect(throws: (any Error).self) {
            _ = try await runtime.dial(
                networkID: tailnet.id, host: "one.tailnet.ts.net", port: 22, timeout: .milliseconds(100))
        }
        #expect(ContinuousClock.now - started < .milliseconds(350))
        // Too little time is no verdict: the node is still the kept one.
        #expect(factory.built.count == 1)

        _ = try await runtime.dial(
            networkID: tailnet.id, host: "two.tailnet.ts.net", port: 22, timeout: .seconds(10))
        #expect(factory.built.count == 2)
    }

    /// A stop that hangs is started once and not waited for past the
    /// caller's deadline.
    @Test func aShortDialDoesNotWaitOutARetiredNodesStop() async throws {
        let factory = FakeNodeFactory(stopDelay: .seconds(2))
        let runtime = makeRuntime(factory.make)
        let store = OverlayNetworkStore(volatileNetworks: [tailnet], runtime: runtime)
        await store.connect(tailnet.id)
        await store.suspend()
        factory.built.first?.state.withLock { $0.failure = .timedOut }

        let started = ContinuousClock.now
        await #expect(throws: (any Error).self) {
            _ = try await runtime.dial(
                networkID: tailnet.id, host: "box.tailnet.ts.net", port: 22, timeout: .milliseconds(200))
        }
        #expect(ContinuousClock.now - started < .seconds(1))
    }

    /// A trial speaks for the node and suspension it started under. One
    /// that finishes after the app was suspended again does not clear the
    /// new mark, even with a stream in hand.
    @Test func aTrialFromBeforeAnotherSuspensionDoesNotSpeakForIt() async throws {
        let factory = BlockingNodeFactory()
        factory.hang.withLock { $0 = nil }
        let runtime = makeRuntime(factory.make, suspectDialTimeout: .seconds(5))
        let store = OverlayNetworkStore(volatileNetworks: [tailnet], runtime: runtime)
        await store.connect(tailnet.id)
        await store.suspend()
        let node = try #require(factory.built.first)
        node.state.withLock { $0.hang = .milliseconds(300) }

        // Its caller gives up; the trial is still dialling.
        await #expect(throws: (any Error).self) {
            _ = try await runtime.dial(
                networkID: tailnet.id, host: "box.tailnet.ts.net", port: 22, timeout: .milliseconds(50))
        }
        await store.suspend()
        // The old trial wins its stream, which nobody takes.
        let released = await eventually { node.state.withLock { $0.releases } == 1 }
        #expect(released)

        // Still on trial: a timeout now costs the node, as on any first dial.
        node.state.withLock {
            $0.hang = nil
            $0.failure = .timedOut
        }
        _ = try await runtime.dial(
            networkID: tailnet.id, host: "box.tailnet.ts.net", port: 22, timeout: .seconds(5))
        #expect(factory.built.count == 2)
    }

    /// A failure that comes straight back may be the peer refusing. The
    /// first one leaves the kept node alone; a second takes it.
    @Test func aQuickFailureRetiresAKeptNodeOnlyTheSecondTime() async throws {
        let factory = FakeNodeFactory()
        let runtime = makeRuntime(factory.make)
        let store = OverlayNetworkStore(volatileNetworks: [tailnet], runtime: runtime)
        await store.connect(tailnet.id)
        await store.suspend()
        factory.built.first?.state.withLock { $0.failure = .dialFailed("connection refused") }

        await #expect(throws: (any Error).self) {
            _ = try await runtime.dial(
                networkID: tailnet.id, host: "box.tailnet.ts.net", port: 22, timeout: .seconds(5))
        }
        #expect(factory.built.count == 1)
        #expect(factory.built.first?.state.withLock { $0.stops } == 0)

        _ = try await runtime.dial(
            networkID: tailnet.id, host: "box.tailnet.ts.net", port: 22, timeout: .seconds(5))
        #expect(factory.built.count == 2)
        #expect(factory.built.first?.state.withLock { $0.stops } == 1)
    }

    /// After a failed trial the rebuilt dial is held to what is left of the
    /// caller's time, whatever the new node does.
    @Test func aRebuiltDialThatHangsEndsAtTheCallersDeadline() async throws {
        let factory = BlockingNodeFactory()
        factory.hang.withLock { $0 = nil }
        let runtime = makeRuntime(factory.make, suspectDialTimeout: .seconds(5))
        let store = OverlayNetworkStore(volatileNetworks: [tailnet], runtime: runtime)
        await store.connect(tailnet.id)
        await store.suspend()
        factory.built.first?.state.withLock { $0.failure = .timedOut }
        // The replacement never answers.
        factory.hang.withLock { $0 = .seconds(20) }

        let started = ContinuousClock.now
        await #expect(throws: (any Error).self) {
            _ = try await runtime.dial(
                networkID: tailnet.id, host: "box.tailnet.ts.net", port: 22, timeout: .milliseconds(500))
        }
        #expect(ContinuousClock.now - started < .seconds(2))
        #expect(factory.built.count == 2)
    }

}

@Suite("Overlay Network cancellation")
struct OverlayNetworkCancellationTests {
    private let zeroTier = OverlayNetwork(
        name: "ZT", settings: .zerotier(networkID: "8056c2e21c000001"))

    private func makeRuntime(_ factory: BlockingNodeFactory) -> OverlayNetworkRuntime {
        OverlayNetworkRuntime(
            secrets: VolatileSecretStore(), stateRoot: temporaryStateRoot(), makeNode: factory.make)
    }

    @Test func aCancelledStartReturnsAtOnceAndAFreshConnectWorks() async throws {
        let factory = BlockingNodeFactory()
        let runtime = makeRuntime(factory)
        runtime.publish([.init(network: tailnet)])

        let starting = Task { try await runtime.start(networkID: tailnet.id, timeout: .seconds(30)) }
        try await Task.sleep(for: .milliseconds(100))
        let cancelled = ContinuousClock.now
        starting.cancel()
        await #expect(throws: TransportError.cancelled) { try await starting.value }
        // Not the node's two seconds, let alone the 30 s timeout.
        #expect(ContinuousClock.now - cancelled < .milliseconds(800))

        // The node that never came up is stopped and discarded; the next
        // Connect builds a new one instead of joining the abandoned start.
        let settled1 = await eventually { await runtime.activeNetworkIDs.isEmpty }
        #expect(settled1)
        factory.hang.withLock { $0 = nil }
        try await runtime.start(networkID: tailnet.id, timeout: .seconds(5))
        #expect(factory.built.count == 2)
        #expect(await runtime.status(networkID: tailnet.id) == .online(addresses: ["100.64.0.2"]))
        // The old node stops before the new one is used.
        #expect(factory.built.first?.state.withLock { $0.stops } == 1)
    }

    @Test func aStreamThatArrivesAfterCancellationIsClosedAndReleased() async throws {
        let factory = BlockingNodeFactory()
        factory.hang.withLock { $0 = .milliseconds(300) }
        let runtime = makeRuntime(factory)
        runtime.publish([.init(network: zeroTier)])

        let dialling = Task {
            try await runtime.dial(networkID: zeroTier.id, host: "10.0.0.2", port: 22, timeout: .seconds(30))
        }
        try await Task.sleep(for: .milliseconds(50))
        dialling.cancel()
        await #expect(throws: TransportError.cancelled) { _ = try await dialling.value }

        let node = try #require(factory.built.first)
        let settled2 = await eventually { node.state.withLock { $0.releases } == 1 }
        #expect(settled2)
        let descriptor = try #require(node.state.withLock { $0.lateDescriptor })
        // Closed: the descriptor no longer names an open file.
        errno = 0
        #expect(fcntl(descriptor, F_GETFD) == -1 && errno == EBADF)
    }

}

/// A tailcat address made for tests: its keys were generated and thrown
/// away, and no server ever held them.
private let tailcatAddress =
    "tcpGFwWCBkoZFXSg4dBEdu4fjp2tm_BpZE5eiKlg3c-8pmFAIjAmFrWCB8zkWp5aaTXSRcU06s9WMJGxXVKGSf_UnkJQQtykEJT2FxWCBHZRmok7n2yjBJAVp9f2iOZjW1bEKJ0KVcOtYcTSIEiWFpAQ"

@Suite("Overlay Network tailcat")
struct OverlayNetworkTailcatTests {
    private let tunnel = OverlayNetwork(name: "Studio", settings: .tailcat)

    @Test func theNodeGetsTheStoredAddressAndTheNetworksServerName() async throws {
        let secrets = VolatileSecretStore()
        let account = try #require(OverlaySecretAccount.secret(for: tunnel))
        try secrets.write(Data(tailcatAddress.utf8), account: account)
        let factory = FakeNodeFactory()
        let runtime = OverlayNetworkRuntime(
            secrets: secrets, stateRoot: temporaryStateRoot(), makeNode: factory.make)
        runtime.publish([.init(network: tunnel, revision: 0)])

        try await runtime.start(networkID: tunnel.id, timeout: .seconds(1))
        #expect(
            factory.built.first?.spec
                == .tailcat(
                    TailcatConfiguration(
                        address: tailcatAddress,
                        serverName: OverlayNetwork.tailcatServerName(for: tunnel.id))))
    }

}
