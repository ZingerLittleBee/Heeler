import CryptoKit
import Foundation
import HeelerCore
import HeelerExtensionCore
import HeelerSSH

package actor RexEndpointSSH {
    private static let retryDelay: Duration = .seconds(10)

    private let control: RexControlLink
    private let settings: RexEndpointSettings
    private let openChannel: @Sendable () async throws -> any HeelerSSHAPIChannel
    private var opened: HeelerSSHTransport?
    private var opening: Task<HeelerSSHTransport, any Error>?
    private var carrying: Task<Void, Never>?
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
        defer { opening = nil }
        do {
            let connection = try await connect()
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

    private func connect() async throws -> HeelerSSHTransport {
        let control = control
        async let version = control.call("server.version").result(JSONValue.self)
        let listed = try await control.call("session.list").result(JSONValue.self)
        if let version = try? await version, RexServerPlatform.kernel(reading: version) == HerdrCoreLocator.windowsKernel {
            throw TransportError.rexEndpointFailed(.windowsNeedsSSH)
        }
        let sessionIDs = RexInventoryWire.sessions(listed)?.map(\.id) ?? []
        guard let sessionID = sessionIDs.first else { throw TransportError.rexEndpointFailed(.noSession) }
        async let leftovers = RexTunnel.leftovers(in: sessionIDs, on: control)
        _ = try await control.call("session.attach", payload: JSONValue.object(["session_id": .string(sessionID)]))
        let key = Curve25519.Signing.PrivateKey()
        let server = try await RexPrivateSSHD.start(
            authorizing: DeviceKey(privateKey: key).openSSHPublicKey, in: sessionID, on: control)
        let stale = await leftovers
        if !stale.isEmpty { Task { await RexTunnel.close(stale, on: control) } }
        return try await HeelerSSHTransport.connect(settings: await sshSettings(for: server, key: key, in: sessionID))
    }

    private func dial(_ server: RexPrivateSSHD, in sessionID: String) async throws -> OverlayStream {
        do {
            let tunnel = try await RexTunnel.dial(
                server.socketPath, in: sessionID, on: control, openChannel: openChannel)
            carrying = tunnel.carrying
            return tunnel.stream
        } catch let error as RexControlError {
            throw TransportError(rexControl: error)
        } catch is RexDataLinkError {
            throw TransportError.rexEndpointFailed(.sshServerFailed)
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
