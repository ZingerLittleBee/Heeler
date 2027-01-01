import CryptoKit
import Foundation
import HeelerCore
import HeelerExtensionCore
import HeelerSSH

package actor RexEndpointSSH {
    private static let retryDelay: Duration = .seconds(10)
    private static let listingLifetime: Duration = .seconds(10)

    private struct WaitingTunnel {
        let path: String
        let making: Task<RexPaneAddress, any Error>
        let upgrading: Task<WebSocketLink, any Error>
        let ticketing: Task<RexDataTicket, any Error>
    }

    private let control: RexControlLink
    private let settings: RexEndpointSettings
    private let openChannel: @Sendable () async throws -> any HeelerSSHAPIChannel
    private var opened: HeelerSSHTransport?
    private var opening: Task<HeelerSSHTransport, any Error>?
    private var carrying: Task<Void, Never>?
    private var waitingTunnel: WaitingTunnel?
    private var asking: Task<JSONValue, any Error>?
    private var listing: (sessionIDs: [String], at: ContinuousClock.Instant)?
    private var failure: (error: any Error, retryAt: ContinuousClock.Instant)?
    private var isClosed = false

    package init(
        control: RexControlLink, settings: RexEndpointSettings,
        openChannel: @escaping @Sendable () async throws -> any HeelerSSHAPIChannel
    ) {
        self.control = control
        self.settings = settings
        self.openChannel = openChannel
    }

    package var current: HeelerSSHTransport? { opened }

    package func connection() async throws -> HeelerSSHTransport {
        if let opened {
            if await opened.isConnected { return opened }
            if self.opened === opened { self.opened = nil }
        }
        if let opened { return opened }
        if let opening { return try await opening.value }
        guard !isClosed else { throw Self.notConnected }
        if let failure, failure.retryAt > .now { throw failure.error }
        let task = Task { try await self.reopen() }
        opening = task
        return try await task.value
    }

    package func askVersion() {
        guard asking == nil else { return }
        asking = Task { [control] in try await control.call("server.version").result(JSONValue.self) }
    }

    package func sessionsListed(_ sessionIDs: [String]) {
        listing = (sessionIDs, .now)
    }

    package func ended() async {
        await carrying?.value
    }

    package func close() async {
        isClosed = true
        let closing = opened
        opened = nil
        try? await closing?.close()
        await carrying?.value
    }

    package func abandon() async {
        isClosed = true
        let closing = opened
        opened = nil
        await closing?.abandon()
    }

    private static var notConnected: TransportError {
        .sshUnreachable(detail: String(localized: "The Host is not connected."))
    }

    private func reopen() async throws -> HeelerSSHTransport {
        defer {
            opening = nil
            dropWaitingTunnel()
        }
        do {
            let connection = try await connectRetryingOnce()
            guard !isClosed else {
                await connection.abandon()
                throw Self.notConnected
            }
            failure = nil
            opened = connection
            let carrying = carrying
            Task {
                await carrying?.value
                await self.lost(connection)
            }
            return connection
        } catch {
            let error = (error as? RexControlError).map(TransportError.init(rexControl:)) ?? error
            failure = error as? TransportError == .rexEndpointFailed(.noSession) ? nil : (error, .now + Self.retryDelay)
            throw error
        }
    }

    private func lost(_ connection: HeelerSSHTransport) async {
        guard opened === connection else { return }
        opened = nil
        await connection.abandon()
    }

    private func connectRetryingOnce() async throws -> HeelerSSHTransport {
        do {
            return try await connect(preparingTunnel: true)
        } catch TransportError.sshUnreachable where !isClosed {
            dropWaitingTunnel()
            return try await connect(preparingTunnel: false)
        }
    }

    private func connect(preparingTunnel: Bool) async throws -> HeelerSSHTransport {
        let control = control
        askVersion()
        let sessionIDs = try await sessionIDs()
        if let version = try? await asking?.value,
            RexServerPlatform.kernel(reading: version) == HerdrCoreLocator.windowsKernel
        {
            throw TransportError.rexEndpointFailed(.windowsNeedsSSH)
        }
        guard let sessionID = sessionIDs.first else { throw TransportError.rexEndpointFailed(.noSession) }
        let leftovers = Task { await RexTunnel.leftovers(in: sessionIDs, on: control) }
        let attaching = Task {
            _ = try await control.call("session.attach", payload: JSONValue.object(["session_id": .string(sessionID)]))
        }
        let folder = RexPrivateSSHD.newFolder()
        let making =
            preparingTunnel
            ? makeTunnel(to: RexPrivateSSHD.socketPath(in: folder), in: sessionID, attaching: attaching) : nil
        Task {
            let own = try? await making?.value
            await RexTunnel.close(leftovers.value.filter { $0 != own }, on: control)
        }
        let key = Curve25519.Signing.PrivateKey()
        let publicKey = DeviceKey(privateKey: key).openSSHPublicKey
        let server = try await Self.settled(attaching) {
            try await RexPrivateSSHD.start(authorizing: publicKey, folder: folder, in: sessionID, on: control)
        }
        try await attaching.value
        let connection = try await HeelerSSHTransport.connect(
            settings: await sshSettings(for: server, key: key, in: sessionID))
        if let home = server.home { await connection.seedPOSIXHome(home) }
        Task { await connection.warmSessionFiles() }
        return connection
    }

    private func sessionIDs() async throws -> [String] {
        let known = listing
        listing = nil
        if let known, !known.sessionIDs.isEmpty, known.at + Self.listingLifetime > .now { return known.sessionIDs }
        let listed = try await control.call("session.list").result(JSONValue.self)
        return RexInventoryWire.sessions(listed)?.map(\.id) ?? []
    }

    private static func settled<Value: Sendable>(
        _ attaching: Task<Void, any Error>, _ work: @Sendable () async throws -> Value
    ) async throws -> Value {
        do {
            return try await work()
        } catch RexControlError.server(let refusal) where refusal.kind == .conflict {
            try await attaching.value
            return try await work()
        }
    }

    private func makeTunnel(
        to path: String, in sessionID: String, attaching: Task<Void, any Error>
    ) -> Task<RexPaneAddress, any Error> {
        let control = control
        let openChannel = openChannel
        let route = RexDataRoute(control: { control }, openChannel: openChannel)
        let making = Task {
            try await Self.settled(attaching) {
                try await RexTunnel.makeBlock(dialing: path, in: sessionID, on: control)
            }
        }
        let opening = Task { try await openChannel() }
        waitingTunnel = WaitingTunnel(
            path: path, making: making,
            upgrading: Task {
                do {
                    _ = try await making.value
                } catch {
                    opening.cancel()
                    Task { try? await opening.value.close(timeout: .seconds(2)) }
                    throw error
                }
                return try await RexDataLink.prepare(
                    route: RexDataRoute(control: { control }, openChannel: { try await opening.value }),
                    source: .tunnelConnection())
            },
            ticketing: Task {
                let address = try await making.value
                try await attaching.value
                return try await RexDataLink.ticket(
                    session: sessionID, block: address.blockID, source: .tunnelConnection(), route: route)
            })
        return making
    }

    private func dropWaitingTunnel() {
        guard let tunnel = waitingTunnel else { return }
        waitingTunnel = nil
        tunnel.ticketing.cancel()
        Task { [control] in
            if let webSocket = try? await tunnel.upgrading.value { await webSocket.disconnect() }
            if let address = try? await tunnel.making.value { await RexTunnel.close(address, on: control) }
        }
    }

    private func dial(_ server: RexPrivateSSHD, in sessionID: String) async throws -> OverlayStream {
        do {
            if let tunnel = try await dialWaitingTunnel(to: server.socketPath) {
                carrying = tunnel.carrying
                return tunnel.stream
            }
            let dialed = try await RexTunnel.dial(
                server.socketPath, in: sessionID, on: control, openChannel: openChannel)
            carrying = dialed.carrying
            return dialed.stream
        } catch let error as RexControlError {
            throw TransportError(rexControl: error)
        } catch is RexDataLinkError {
            throw TransportError.rexEndpointFailed(.sshServerFailed)
        }
    }

    private func dialWaitingTunnel(
        to path: String
    ) async throws -> (stream: OverlayStream, carrying: Task<Void, Never>)? {
        guard let tunnel = waitingTunnel, tunnel.path == path, let address = try? await tunnel.making.value
        else { return nil }
        waitingTunnel = nil
        do {
            return try await RexTunnel.dial(
                address, on: control, openChannel: openChannel, upgrading: tunnel.upgrading,
                ticketing: tunnel.ticketing)
        } catch is RexDataLinkError {
            return nil
        }
    }

    private func sshSettings(
        for server: RexPrivateSSHD, key: Curve25519.Signing.PrivateKey, in sessionID: String
    ) async -> SSHTransportSettings {
        let host = settings.endpoint.host
        let port = 22
        let knownHosts = InMemoryKnownHostsStore()
        await knownHosts.setFingerprint(HostKeyFingerprint(publicKeyBlob: server.hostKey), host: host, port: port)
        let tunnel = OverlayRoute(networkName: "Rex") { _, _, _ in try await self.dial(server, in: sessionID) }
        var ssh = SSHTransportSettings(
            routes: [SSHRoute(host: host, port: port, overlay: tunnel, id: settings.routeID)],
            username: server.username,
            credentials: .ed25519(key),
            hostKeyPolicy: HostKeyPolicy(knownHosts: knownHosts) { _ in false },
            socket: .defaultSession)
        ssh.serverKind = .rex
        ssh.sftpRefusal = settings.sftpRefusal
        ssh.rememberedFacts = settings.rememberedFacts
        return ssh
    }
}
