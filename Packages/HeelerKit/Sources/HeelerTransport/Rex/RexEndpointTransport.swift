import Foundation
import HeelerChatCore
import HeelerCore
import HeelerSSH

package struct RexEndpointSettings: Sendable {
    package let endpoint: RexEndpoint
    package let overlay: OverlayRoute?
    package let routeID: UUID?
    package var sftpRefusal: HostSFTPRefusal?
    package var rememberedFacts: RememberedHostFacts?

    package init(endpoint: RexEndpoint, overlay: OverlayRoute? = nil, routeID: UUID? = nil) {
        self.endpoint = endpoint
        self.overlay = overlay
        self.routeID = routeID
    }

    package init?(
        host: HeelerCore.Host,
        overlayRoute: (UUID) -> OverlayRoute,
        sftpRefusals: HostSFTPRefusals = .shared,
        rememberedFacts: RememberedHostFactsRegistry = .shared
    ) {
        guard let endpoint = host.rexEndpoint else { return nil }
        self.init(
            endpoint: endpoint,
            overlay: host.primaryRoute.overlayNetworkID.map(overlayRoute),
            routeID: host.primaryRoute.id)
        sftpRefusal = sftpRefusals.refusal(for: HostMachine.Connection(host))
        self.rememberedFacts = rememberedFacts.facts(for: host)
    }
}

package actor RexEndpointTransport: RexTransport {
    private static let openTimeout: Duration = .seconds(15)

    package nonisolated let control: RexControlLink
    private let settings: RexEndpointSettings
    private let controlChannel: RexEndpointChannel
    package nonisolated let ssh: RexEndpointSSH
    private nonisolated let host: RexEndpointHost
    private nonisolated let channels = DataChannels()

    private init(settings: RexEndpointSettings, controlChannel: RexEndpointChannel, control: RexControlLink) {
        self.settings = settings
        self.controlChannel = controlChannel
        self.control = control
        let channels = channels
        ssh = RexEndpointSSH(control: control, settings: settings) {
            try await channels.open(to: settings, timeout: Self.openTimeout)
        }
        host = RexEndpointHost(ssh: ssh)
    }

    package static func connect(
        settings: RexEndpointSettings, resuming previous: RexControlLink? = nil
    ) async throws -> RexEndpointTransport {
        let channel = try await RexEndpointChannel.open(
            to: settings.endpoint, overlay: settings.overlay, timeout: openTimeout)
        do {
            let control = try await RexControlLink.open(over: channel, resuming: previous)
            let transport = RexEndpointTransport(settings: settings, controlChannel: channel, control: control)
            await transport.ssh.askVersion()
            return transport
        } catch let error as RexControlError {
            throw openingFailure(error)
        } catch is CancellationError {
            throw TransportError.cancelled
        }
    }

    package static func connectSSH(settings: RexEndpointSettings) async throws -> HeelerSSHTransport {
        let endpoint = try await connect(settings: settings)
        do {
            let connection = try await endpoint.ssh.connection()
            Task {
                await endpoint.ssh.ended()
                await endpoint.close()
            }
            return connection
        } catch {
            await endpoint.close()
            throw error
        }
    }

    package nonisolated var routeID: UUID? { settings.routeID }
    package nonisolated var socket: RexSocket? { nil }
    package nonisolated var foundSocket: RexSocket? { nil }
    package nonisolated var foundKernel: String? { nil }

    package var isConnected: Bool {
        get async {
            guard await !channels.isClosed else { return false }
            return await control.isOpen
        }
    }

    package func reconnectControl(resuming _: Bool) async throws -> RexControlLink {
        throw TransportError.sshUnreachable(detail: String(localized: "The Host is not connected."))
    }

    package func sessionsListed(_ sessionIDs: [String]) async {
        await ssh.sessionsListed(sessionIDs)
    }

    package func openDataChannel() async throws -> any HeelerSSHAPIChannel {
        try await channels.open(to: settings, timeout: Self.openTimeout)
    }

    package nonisolated var reads: any RexHostReads { host }
    package nonisolated var amp: (any AmpChatHost)? { host }
    package nonisolated var staging: any RexHostStaging { host }
    package nonisolated var extensionPlacing: any RexHostExtensionPlacing { host }
    package nonisolated var gitHub: any GitHubHostCLI { host }
    package nonisolated var browsing: any RexHostBrowsing { host }
    package nonisolated var projects: (any RexHostProjects)? { host }
    package nonisolated var hostServices: (any HostServices)? { host }
    package nonisolated var hostHelperHost: (any HostHelperHost)? { host }

    package func close() async {
        await ssh.close()
        await control.close()
        controlChannel.cancel()
        await channels.close()
    }

    package func abandon() async {
        await ssh.abandon()
        await control.disconnect()
        controlChannel.cancel()
        await channels.close()
    }

    private static func openingFailure(_ error: RexControlError) -> TransportError {
        switch error {
        case .upgradeRefused(status: 401), .upgradeRefused(status: 403):
            .rexEndpointFailed(.accountRefused)
        case .upgradeRefused(status: 502...504):
            .rexEndpointFailed(.unreachable(String(localized: "Tailscale answered on the Host, but Rex did not")))
        case .upgradeRefused, .upgradeFailed:
            .rexEndpointFailed(.notRex)
        default:
            TransportError(rexControl: error)
        }
    }
}

private actor DataChannels {
    private final class Entry {
        weak var channel: RexEndpointChannel?

        init(_ channel: RexEndpointChannel) {
            self.channel = channel
        }
    }

    private var entries: [Entry] = []
    private(set) var isClosed = false

    func open(to settings: RexEndpointSettings, timeout: Duration) async throws -> any HeelerSSHAPIChannel {
        guard !isClosed else { throw Self.notConnected }
        let channel = try await RexEndpointChannel.open(
            to: settings.endpoint, overlay: settings.overlay, timeout: timeout)
        guard !isClosed else {
            channel.cancel()
            throw Self.notConnected
        }
        entries.removeAll { $0.channel == nil }
        entries.append(Entry(channel))
        return channel
    }

    func close() {
        isClosed = true
        for entry in entries { entry.channel?.cancel() }
        entries = []
    }

    private static var notConnected: TransportError {
        .sshUnreachable(detail: String(localized: "The Host is not connected."))
    }
}
