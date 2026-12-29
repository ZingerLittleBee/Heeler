import Foundation
import HeelerChatCore
import HeelerCore
import HeelerSSH

package struct RexEndpointSettings: Sendable {
    package let endpoint: RexEndpoint
    package let overlay: OverlayRoute?
    package let routeID: UUID?

    package init(endpoint: RexEndpoint, overlay: OverlayRoute? = nil, routeID: UUID? = nil) {
        self.endpoint = endpoint
        self.overlay = overlay
        self.routeID = routeID
    }

    package init?(
        host: HeelerCore.Host, overlays: any OverlayRouteResolver = OverlayRouteDefaults.current()
    ) {
        guard let endpoint = host.rexEndpoint else { return nil }
        self.init(
            endpoint: endpoint,
            overlay: host.primaryRoute.overlayNetworkID.map(overlays.route(for:)),
            routeID: host.primaryRoute.id)
    }
}

package actor RexEndpointTransport: RexTransport {
    private static let openTimeout: Duration = .seconds(15)

    private final class OpenChannel {
        weak var channel: RexEndpointChannel?

        init(_ channel: RexEndpointChannel) {
            self.channel = channel
        }
    }

    package nonisolated let control: RexControlLink
    private let settings: RexEndpointSettings
    private let controlChannel: RexEndpointChannel
    private var dataChannels: [OpenChannel] = []
    private var isClosed = false

    private init(settings: RexEndpointSettings, controlChannel: RexEndpointChannel, control: RexControlLink) {
        self.settings = settings
        self.controlChannel = controlChannel
        self.control = control
    }

    package static func connect(
        settings: RexEndpointSettings, resuming previous: RexControlLink? = nil
    ) async throws -> RexEndpointTransport {
        let channel = try await RexEndpointChannel.open(
            to: settings.endpoint, overlay: settings.overlay, timeout: openTimeout)
        do {
            let control = try await RexControlLink.open(over: channel, resuming: previous)
            return RexEndpointTransport(settings: settings, controlChannel: channel, control: control)
        } catch let error as RexControlError {
            throw openingFailure(error)
        } catch is CancellationError {
            throw TransportError.cancelled
        }
    }

    package nonisolated var routeID: UUID? { settings.routeID }
    package nonisolated var socket: RexSocket? { nil }
    package nonisolated var foundSocket: RexSocket? { nil }
    package nonisolated var foundKernel: String? { nil }

    package var isConnected: Bool {
        get async {
            guard !isClosed else { return false }
            return await control.isOpen
        }
    }

    package func reconnectControl(resuming _: Bool) async throws -> RexControlLink {
        throw TransportError.sshUnreachable(detail: String(localized: "The Host is not connected."))
    }

    package func openDataChannel() async throws -> any HeelerSSHAPIChannel {
        guard !isClosed else {
            throw TransportError.sshUnreachable(detail: String(localized: "The Host is not connected."))
        }
        let channel = try await RexEndpointChannel.open(
            to: settings.endpoint, overlay: settings.overlay, timeout: Self.openTimeout)
        guard !isClosed else {
            channel.cancel()
            throw TransportError.sshUnreachable(detail: String(localized: "The Host is not connected."))
        }
        dataChannels.removeAll { $0.channel == nil }
        dataChannels.append(OpenChannel(channel))
        return channel
    }

    package nonisolated var reads: any RexHostReads { RexEndpointHost() }
    package nonisolated var staging: any RexHostStaging { RexEndpointHost() }
    package nonisolated var extensionPlacing: any RexHostExtensionPlacing { RexEndpointHost() }
    package nonisolated var gitHub: any GitHubHostCLI { RexEndpointHost() }
    package nonisolated var browsing: any RexHostBrowsing { RexEndpointHost() }

    package func close() async {
        isClosed = true
        await control.close()
        cancelChannels()
    }

    package func abandon() async {
        isClosed = true
        await control.disconnect()
        cancelChannels()
    }

    private func cancelChannels() {
        controlChannel.cancel()
        for open in dataChannels {
            open.channel?.cancel()
        }
        dataChannels = []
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

private struct RexEndpointHost: RexHostReads, RexHostStaging, RexHostExtensionPlacing, GitHubHostCLI, RexHostBrowsing {
    private var unavailable: TransportError {
        .hostFeatureUnavailable(feature: String(localized: "Heeler reaches this Host through Rex only, without SSH"))
    }

    func readFileSlice(_: RemoteFileRange) async throws -> RemoteFileSlice { throw unavailable }

    func readHostFileRange(_: RemoteFileRange) async throws -> RemoteFileSlice { throw unavailable }

    func readHostFileHeadAndTailResult(
        path _: String, headBytes _: Int, tailBytes _: Int, expectedSize _: UInt64?
    ) async throws -> RemoteFileHeadAndTailResult { throw unavailable }

    func fileStatus(atPath _: String) async throws -> RemoteFileStatus? { throw unavailable }

    func listFiles(_: RemoteFileListingRequest) async throws -> RemoteFileListing? { throw unavailable }

    func hostHomeDirectory() async throws -> String { throw unavailable }

    func readProcesses(_: HostProcessReader.Request) async throws -> [String: HostProcessReader.Facts] {
        throw unavailable
    }

    func stageImage(
        _: PreparedImage, progress _: @escaping @Sendable (AttachmentStageProgress) async -> Void
    ) async throws -> StagedImage { throw unavailable }

    func stageFile(
        _: PreparedFile, progress _: @escaping @Sendable (AttachmentStageProgress) async -> Void
    ) async throws -> StagedFile { throw unavailable }

    func placeHeelersExtension(_: Data, inFolder _: String) async throws { throw unavailable }

    func remoteHomeDirectory() async throws -> String { throw unavailable }

    func listDirectories(at _: String) async throws -> RemoteDirectoryListing { throw unavailable }
}
