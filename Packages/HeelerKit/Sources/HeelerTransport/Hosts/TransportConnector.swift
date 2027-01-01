import Foundation
import HeelerCore

/// Opens a connected Transport for the given settings: the seam between UI
/// stores and real SSH. Production is `SSHTransportConnector`; tests inject
/// a scripted fake, so screen logic never touches an SSH library (ADR 0011).
package protocol TransportConnector: Sendable {
    func connect(settings: SSHTransportSettings) async throws -> any Transport

    /// Dials a herdr-core Host. It never reaches `connect`'s Herdr TUI
    /// transport, and connecting starts no core (ADR 0031).
    func connectCore(settings: SSHTransportSettings) async throws -> any HerdrCoreTransport

    /// Dials a tmux Host. It reaches SSH and the tmux command-line client and
    /// nothing else, and connecting starts no server (ADR 0044).
    func connectTmux(settings: SSHTransportSettings) async throws -> any TmuxTransport

    /// Dials a Rex Host: SSH, a channel to its server's socket, and the control
    /// link's hello, carrying `previous`'s reconnect token when there is one.
    /// With no socket in `settings` it looks for one first. It never runs
    /// `rex`, and connecting starts no server (ADR 0049).
    func connectRex(
        settings: SSHTransportSettings, resuming previous: RexControlLink?
    ) async throws -> any RexTransport

    func connectRexEndpoint(
        settings: RexEndpointSettings, resuming previous: RexControlLink?
    ) async throws -> any RexTransport

    /// Dials an unconfirmed Host for the one exec that detects its Server Kind.
    /// It reaches SSH and nothing past it, so no server starts (ADR 0031).
    func connectForDetection(
        settings: SSHTransportSettings
    ) async throws -> any ServerKindDetectionConnection

    /// Which of `candidates`, indices into the settings' routes, reaches the
    /// Host's trusted key first; nil when none does. It signs in nowhere and
    /// keeps no connection (ADR 0058).
    func reachableRoute(among candidates: [Int], settings: SSHTransportSettings) async -> Int?

    /// Dials a Host for a port preview's pages: SSH and nothing past it, on
    /// a connection none of the Host's Servers uses (ADR 0062).
    func connectForPortPreview(
        settings: SSHTransportSettings
    ) async throws -> any PortPreviewConnection
}

extension TransportConnector {
    /// A connector that cannot look says no route is in reach, so a Host
    /// stays on the route it holds.
    package func reachableRoute(among candidates: [Int], settings: SSHTransportSettings) async -> Int? {
        nil
    }

    package func connectForDetection(
        settings: SSHTransportSettings
    ) async throws -> any ServerKindDetectionConnection {
        throw TransportError.hostFeatureUnavailable(feature: String(localized: "Server Kind detection"))
    }

    package func connectForPortPreview(
        settings: SSHTransportSettings
    ) async throws -> any PortPreviewConnection {
        throw TransportError.hostFeatureUnavailable(feature: String(localized: "Port Preview"))
    }

    /// A connector that serves only Herdr TUI Hosts says so.
    package func connectCore(settings: SSHTransportSettings) async throws -> any HerdrCoreTransport {
        throw TransportError.hostFeatureUnavailable(feature: String(localized: "Herdr Core Hosts"))
    }

    package func connectTmux(settings: SSHTransportSettings) async throws -> any TmuxTransport {
        throw TransportError.hostFeatureUnavailable(feature: String(localized: "Tmux Hosts"))
    }

    package func connectRex(
        settings: SSHTransportSettings, resuming _: RexControlLink?
    ) async throws -> any RexTransport {
        throw TransportError.hostFeatureUnavailable(feature: String(localized: "Rex Hosts"))
    }

    package func connectRexEndpoint(
        settings _: RexEndpointSettings, resuming _: RexControlLink?
    ) async throws -> any RexTransport {
        throw TransportError.hostFeatureUnavailable(feature: String(localized: "Rex Hosts"))
    }

    /// Dials a Rex Host as a new client.
    package func connectRex(settings: SSHTransportSettings) async throws -> any RexTransport {
        try await connectRex(settings: settings, resuming: nil)
    }
}

/// The one production SSH backend: libssh2 reaching the herdr socket over
/// direct-streamlocal (ADR 0011). There is deliberately no second path — a
/// Host that denies stream-local forwarding is a server policy to fix, not a
/// case to fall back from.
package struct SSHTransportConnector: TransportConnector {
    package func connect(settings: SSHTransportSettings) async throws -> any Transport {
        // No Herdr TUI request ever goes to a herdr-core Host, whose core is
        // not the server this transport speaks to, or to a Host whose kind is
        // not confirmed yet.
        guard settings.serverKind == .herdrTUI else {
            throw TransportError.hostFeatureUnavailable(
                feature: String(localized: "Herdr TUI on a \(settings.serverKind.displayName) Host"))
        }
        return try await HeelerSSHTransport.connect(settings: settings)
    }

    package func connectForDetection(
        settings: SSHTransportSettings
    ) async throws -> any ServerKindDetectionConnection {
        try await HeelerSSHTransport.connect(settings: settings)
    }

    package func reachableRoute(among candidates: [Int], settings: SSHTransportSettings) async -> Int? {
        await HeelerSSHTransport.reachableRoute(among: candidates, settings: settings)
    }

    package func connectForPortPreview(
        settings: SSHTransportSettings
    ) async throws -> any PortPreviewConnection {
        try await HeelerSSHTransport.connect(settings: settings)
    }

    package func connectCore(settings: SSHTransportSettings) async throws -> any HerdrCoreTransport {
        HerdrCoreSSHTransport(
            connection: try await HeelerSSHTransport.connect(settings: settings),
            session: settings.coreSessionName)
    }

    package func connectTmux(settings: SSHTransportSettings) async throws -> any TmuxTransport {
        TmuxSSHTransport(
            connection: try await HeelerSSHTransport.connect(settings: settings),
            socketName: settings.tmuxSocketName, storedPaths: settings.tmuxPaths)
    }

    package func connectRex(
        settings: SSHTransportSettings, resuming previous: RexControlLink?
    ) async throws -> any RexTransport {
        try await RexSSHTransport.connect(
            over: try await HeelerSSHTransport.connect(settings: settings), socket: settings.rexSocket,
            resuming: previous)
    }

    package func connectRexEndpoint(
        settings: RexEndpointSettings, resuming previous: RexControlLink?
    ) async throws -> any RexTransport {
        try await RexEndpointTransport.connect(settings: settings, resuming: previous)
    }

    package init() {}
}

extension SSHTransportSettings {
    /// Transport settings for a catalog Host, given resolved credentials and
    /// the TOFU policy the UI wires up. Every route of the Host is offered
    /// to the race, and the Host's key is trusted by Host, whichever route
    /// reaches it (ADR 0022). `overlays` resolves each route's Overlay
    /// Network, if it names one; the route itself fails the dial when that
    /// network has since been removed. The race runs only while no connection
    /// to the Host stands: `routeLeases` keeps the route they hold (ADR 0058).
    /// `sftpRefusals` keeps the Host's refusal of SFTP past one connection,
    /// and `rememberedFacts` what earlier connections read from the Host.
    package init(
        host: HeelerCore.Host,
        credentials: SSHCredentials,
        hostKeyPolicy: HostKeyPolicy,
        overlays: any OverlayRouteResolver = OverlayRouteDefaults.current(),
        routeLeases: HostRouteLeases = .shared,
        sftpRefusals: HostSFTPRefusals = .shared,
        rememberedFacts: RememberedHostFactsRegistry = .shared
    ) {
        self.init(
            host: host,
            credentials: credentials,
            hostKeyPolicy: hostKeyPolicy,
            overlayRoute: { overlays.route(for: $0) },
            routeLeases: routeLeases,
            sftpRefusals: sftpRefusals,
            rememberedFacts: rememberedFacts)
    }

    package init(
        host: HeelerCore.Host,
        credentials: SSHCredentials,
        hostKeyPolicy: HostKeyPolicy,
        overlayRoute: (UUID) -> OverlayRoute,
        routeLeases: HostRouteLeases = .shared,
        sftpRefusals: HostSFTPRefusals = .shared,
        rememberedFacts: RememberedHostFactsRegistry = .shared
    ) {
        self.init(
            routes: host.routesInUse.map { route in
                SSHRoute(
                    host: route.address.trimmingCharacters(in: .whitespaces),
                    port: route.port,
                    jump: route.usesJumpHost
                        ? SSHJumpSettings(
                            host: route.jumpAddress.trimmingCharacters(in: .whitespaces),
                            port: route.jumpPort,
                            username: host.jumpUsername(on: route),
                            credentials: credentials)
                        : nil,
                    overlay: route.overlayNetworkID.map(overlayRoute),
                    id: route.id)
            },
            username: host.username,
            credentials: credentials,
            hostKeyPolicy: hostKeyPolicy,
            hostKeyTrust: .host(host.id),
            socket: host.socketLocation)
        routeLease = HostRouteLease(host: HostMachine.Connection(host), leases: routeLeases)
        sftpRefusal = sftpRefusals.refusal(for: HostMachine.Connection(host))
        self.rememberedFacts = rememberedFacts.facts(for: host)
        serverKind = host.serverKind
        coreSessionName = HerdrCoreSessionName.normalized(host.sessionName)
        tmuxSocketName = host.tmuxSocketName
        tmuxPaths = host.storedTmuxPaths
        rexSocket = host.rexSocket
        rexEndpoint = RexEndpointSettings(
            host: host, overlayRoute: overlayRoute, sftpRefusals: sftpRefusals, rememberedFacts: rememberedFacts)
        // A Pairing Code v2 endpoint (ADR 0023) replaces the `herdr` on the
        // SSH PATH for every herdr exec; `socket` already names its socket.
        if let endpoint = host.herdrEndpoint,
            let launcher = HerdrLauncher(
                executablePath: endpoint.executablePath, socketPath: endpoint.socketPath)
        {
            herdrLauncher = launcher
            sessionListCommand = launcher.sessionListCommand
            pluginListCommand = launcher.pluginListCommand
            notificationConfigDirCommand = launcher.notificationConfigDirCommand
        }
    }
}
