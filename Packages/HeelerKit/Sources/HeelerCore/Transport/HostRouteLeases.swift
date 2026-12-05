import Foundation

/// The Host a connection is one of several to, and where its route is kept
/// (ADR 0058).
package struct HostRouteLease: Sendable {
    package let host: HostMachine.Connection
    package var leases: HostRouteLeases = .shared

    package init(host: HostMachine.Connection, leases: HostRouteLeases = .shared) {
        self.host = host
        self.leases = leases
    }
}

/// The one route each Host's connections take (ADR 0058).
///
/// A Host's Servers each keep an SSH connection of their own. The first
/// connection to reach the Host settles its route, and while any connection
/// still holds that route every later dial takes it alone: another Server, a
/// reconnect, Preflight, a plugin install. Only a Host with no connection
/// left races its routes again.
///
/// A route is an index into the Host's routes: its records each give the
/// same route an id of their own.
package actor HostRouteLeases {
    package static let shared = HostRouteLeases(defaults: .standard)

    private static let persistedRoutesKey = "hostRouteLeases.lastWinningRoutes"
    private static let maxPersistedRoutes = 64

    private struct PersistedRouteEntry: Codable {
        let host: HostMachine.Connection
        let route: Int
    }

    /// How long a route the Host was moved to stands with no connection on
    /// it, while the Host's Servers redial.
    package static let moveGrace: Duration = .seconds(15)

    /// How often one dial gives way to a route the Host settled on meanwhile.
    /// Once is all a cold start needs; the bound keeps a route that keeps
    /// moving from holding a dial for good.
    private static let dialPasses = 3

    package typealias Liveness = @Sendable () async -> Bool

    private struct Lease {
        var route: Int
        var holders: [UUID: Liveness] = [:]
        var standsUntil: ContinuousClock.Instant?
        var isDiscoveryOnly = false
    }

    private struct DiscoveryWaiter {
        let id: UUID
        let continuation: CheckedContinuation<Int?, any Error>
    }

    private struct Discovery {
        let leader: UUID
        var waiters: [DiscoveryWaiter] = []
    }

    private enum DialTurn: Sendable {
        case follow(Int)
        case discover(UUID)
    }

    private struct StashedConnection {
        let id: UUID
        let route: Int
        let connection: any AnyObject & Sendable
        let close: @Sendable () async -> Void
        let expiration: Task<Void, Never>
    }

    private var leases: [HostMachine.Connection: Lease] = [:]
    private var lastWinningRoutes: [HostMachine.Connection: Int] = [:]
    private var hasLoadedPersistedRoutes = false
    private nonisolated(unsafe) let defaults: UserDefaults?
    private var discoveries: [HostMachine.Connection: Discovery] = [:]
    private var pendingDiscoveryWaiters: Set<UUID> = []
    private var cancelledDiscoveryWaiters: Set<UUID> = []
    private var stashedConnections: [HostMachine.Connection: StashedConnection] = [:]
    private let now: @Sendable () -> ContinuousClock.Instant

    package init(
        defaults: UserDefaults? = nil,
        now: @escaping @Sendable () -> ContinuousClock.Instant = { ContinuousClock.now }
    ) {
        self.defaults = defaults
        self.now = now
    }

    private func ensurePersistedRoutesLoaded() {
        guard !hasLoadedPersistedRoutes else { return }
        hasLoadedPersistedRoutes = true
        guard let defaults,
            let data = defaults.data(forKey: Self.persistedRoutesKey),
            let entries = try? JSONDecoder().decode([PersistedRouteEntry].self, from: data)
        else { return }
        for entry in entries where entry.route >= 0 && lastWinningRoutes[entry.host] == nil {
            lastWinningRoutes[entry.host] = entry.route
        }
    }

    private func persistLastWinningRoutes() {
        guard let defaults else { return }
        if lastWinningRoutes.isEmpty {
            defaults.removeObject(forKey: Self.persistedRoutesKey)
            return
        }
        let entries = lastWinningRoutes.prefix(Self.maxPersistedRoutes).map {
            PersistedRouteEntry(host: $0.key, route: $0.value)
        }
        if let data = try? JSONEncoder().encode(entries) {
            defaults.set(data, forKey: Self.persistedRoutesKey)
        }
    }

    private func recordLastWinningRoute(_ route: Int, for host: HostMachine.Connection) {
        ensurePersistedRoutesLoaded()
        guard lastWinningRoutes[host] != route else { return }
        lastWinningRoutes[host] = route
        persistLastWinningRoutes()
    }

    /// The route the Host's connections hold, or nil when none does and the
    /// next dial races.
    package func route(for host: HostMachine.Connection) async -> Int? {
        await prune(host)
        return leases[host]?.route
    }

    /// The route that most recently connected to `host`, or nil when none is
    /// remembered (or `release` cleared it for a fresh race).
    package func lastWinningRoute(for host: HostMachine.Connection) -> Int? {
        ensurePersistedRoutesLoaded()
        return lastWinningRoutes[host]
    }

    package func hold(
        _ route: Int, for host: HostMachine.Connection, while isAlive: @escaping Liveness
    ) async -> Int {
        await prune(host)
        if let lease = leases[host], lease.route != route {
            recordLastWinningRoute(lease.route, for: host)
            return lease.route
        }
        var lease = leases[host] ?? Lease(route: route)
        lease.holders[UUID()] = isAlive
        if lease.isDiscoveryOnly {
            lease.isDiscoveryOnly = false
            lease.standsUntil = nil
        }
        leases[host] = lease
        recordLastWinningRoute(route, for: host)
        return route
    }

    package func publishDiscoveredRoute(_ route: Int, for host: HostMachine.Connection) {
        if leases[host] == nil {
            leases[host] = Lease(
                route: route,
                standsUntil: now().advanced(by: Self.moveGrace),
                isDiscoveryOnly: true)
        }
        recordLastWinningRoute(route, for: host)
        let settled = leases[host]?.route ?? route
        if let discovery = discoveries.removeValue(forKey: host) {
            for waiter in discovery.waiters {
                waiter.continuation.resume(returning: settled)
            }
        }
    }

    package func move(_ host: HostMachine.Connection, to route: Int) {
        leases[host] = Lease(route: route, standsUntil: now().advanced(by: Self.moveGrace))
        recordLastWinningRoute(route, for: host)
        if let stashed = stashedConnections[host], stashed.route != route {
            discardStashedConnection(for: host)
        }
        if let discovery = discoveries.removeValue(forKey: host) {
            for waiter in discovery.waiters {
                waiter.continuation.resume(returning: route)
            }
        }
    }

    package func release(_ host: HostMachine.Connection) {
        ensurePersistedRoutesLoaded()
        leases[host] = nil
        if lastWinningRoutes.removeValue(forKey: host) != nil {
            persistLastWinningRoutes()
        }
        discardStashedConnection(for: host)
    }

    package func stashVerifiedConnection<Connection: AnyObject & Sendable>(
        _ connection: Connection,
        route: Int,
        for host: HostMachine.Connection,
        lifetime: Duration = HostRouteLeases.moveGrace,
        close: @escaping @Sendable (Connection) async -> Void
    ) {
        discardStashedConnection(for: host)
        let id = UUID()
        let closeErased: @Sendable () async -> Void = { await close(connection) }
        let expiration = Task { [weak self] in
            do { try await Task.sleep(for: lifetime) } catch { return }
            await self?.expireStashedConnection(id: id, for: host)
        }
        stashedConnections[host] = StashedConnection(
            id: id, route: route, connection: connection, close: closeErased, expiration: expiration)
    }

    package func takeVerifiedConnection<Connection: AnyObject & Sendable>(
        as _: Connection.Type = Connection.self,
        for host: HostMachine.Connection,
        route: Int
    ) -> Connection? {
        guard let stashed = stashedConnections[host],
            stashed.route == route,
            let typed = stashed.connection as? Connection
        else { return nil }
        stashedConnections[host] = nil
        stashed.expiration.cancel()
        return typed
    }

    package func discardStashedConnection(for host: HostMachine.Connection) {
        guard let stashed = stashedConnections.removeValue(forKey: host) else { return }
        stashed.expiration.cancel()
        let close = stashed.close
        Task { await close() }
    }

    private func expireStashedConnection(id: UUID, for host: HostMachine.Connection) {
        guard let stashed = stashedConnections[host], stashed.id == id else { return }
        stashedConnections[host] = nil
        let close = stashed.close
        Task { await close() }
    }

    package nonisolated func connect<Connection: AnyObject & Sendable>(
        to host: HostMachine.Connection,
        dial: @Sendable (_ leased: Int?) async throws -> (connection: Connection, route: Int),
        isAlive: @escaping @Sendable (Connection) async -> Bool,
        close: @Sendable (Connection) async -> Void
    ) async throws -> Connection {
        for _ in 0..<Self.dialPasses {
            let turn: DialTurn
            do {
                turn = try await acquireDialTurn(for: host)
            } catch is CancellationError {
                throw TransportError.cancelled
            }
            let leased: Int?
            let discoveryLeader: UUID?
            switch turn {
            case .follow(let route):
                leased = route
                discoveryLeader = nil
            case .discover(let leader):
                leased = nil
                discoveryLeader = leader
            }
            let dialed: (connection: Connection, route: Int)
            do {
                dialed = try await dial(leased)
            } catch {
                if let discoveryLeader {
                    await finishDiscovery(discoveryLeader, for: host, route: nil)
                }
                throw error
            }
            let settled = await hold(dialed.route, for: host) { [weak connection = dialed.connection] in
                guard let connection else { return false }
                return await isAlive(connection)
            }
            if let discoveryLeader {
                await finishDiscovery(discoveryLeader, for: host, route: settled)
            }
            if settled == dialed.route { return dialed.connection }
            await close(dialed.connection)
            guard !Task.isCancelled else { throw TransportError.cancelled }
        }
        throw TransportError.timedOut
    }

    private func acquireDialTurn(for host: HostMachine.Connection) async throws -> DialTurn {
        while true {
            try Task.checkCancellation()
            await prune(host)
            if let route = leases[host]?.route {
                return .follow(route)
            }
            if discoveries[host] == nil {
                let leader = UUID()
                discoveries[host] = Discovery(leader: leader)
                return .discover(leader)
            }
            let waited = try await waitForDiscovery(of: host)
            if let waited {
                return .follow(waited)
            }
        }
    }

    private func waitForDiscovery(of host: HostMachine.Connection) async throws -> Int? {
        let id = UUID()
        pendingDiscoveryWaiters.insert(id)
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                let wasPending = pendingDiscoveryWaiters.remove(id) != nil
                if Task.isCancelled || cancelledDiscoveryWaiters.remove(id) != nil || !wasPending {
                    continuation.resume(throwing: CancellationError())
                } else if let route = leases[host]?.route {
                    continuation.resume(returning: route)
                } else if discoveries[host] != nil {
                    discoveries[host]?.waiters.append(DiscoveryWaiter(id: id, continuation: continuation))
                } else {
                    continuation.resume(returning: nil)
                }
            }
        } onCancel: {
            Task { await self.cancelDiscoveryWaiter(id, for: host) }
        }
    }

    private func cancelDiscoveryWaiter(_ id: UUID, for host: HostMachine.Connection) {
        if var discovery = discoveries[host],
            let index = discovery.waiters.firstIndex(where: { $0.id == id })
        {
            let waiter = discovery.waiters.remove(at: index)
            discoveries[host] = discovery
            waiter.continuation.resume(throwing: CancellationError())
            return
        }
        if pendingDiscoveryWaiters.remove(id) != nil {
            cancelledDiscoveryWaiters.insert(id)
        }
    }

    private func finishDiscovery(_ leader: UUID, for host: HostMachine.Connection, route: Int?) {
        if route == nil, let lease = leases[host], lease.isDiscoveryOnly, lease.holders.isEmpty {
            leases[host] = nil
        }
        guard let discovery = discoveries[host], discovery.leader == leader else { return }
        discoveries[host] = nil
        for waiter in discovery.waiters {
            waiter.continuation.resume(returning: route)
        }
    }

    /// Drops the connections that are gone, and the lease with the last one.
    /// The liveness checks suspend, so holders are dropped by id: a lease
    /// moved or released meanwhile keeps what it was given since.
    private func prune(_ host: HostMachine.Connection) async {
        guard let holders = leases[host]?.holders else { return }
        var gone: [UUID] = []
        for (id, isAlive) in holders where !(await isAlive()) {
            gone.append(id)
        }
        guard var lease = leases[host] else { return }
        for id in gone {
            lease.holders[id] = nil
        }
        let stands = lease.standsUntil.map { now() < $0 } ?? false
        leases[host] = lease.holders.isEmpty && !stands ? nil : lease
    }
}
