import Foundation
import HeelerCore
import HeelerTransport
import Observation

@MainActor
@Observable
package final class RexEndpointSetup {
    package var name: String
    package var icon: HostIcon
    package var address: String
    package var overlayNetworkID: UUID?
    package private(set) var isConnecting = false
    package private(set) var failure: TransportError?
    package private(set) var saveFailure: (any Error)?

    @ObservationIgnored private let catalog: HostStore
    @ObservationIgnored private let connector: any TransportConnector
    @ObservationIgnored private let overlays: any OverlayRouteResolver
    @ObservationIgnored private let editing: Host?

    package init(
        catalog: HostStore, editing: Host? = nil,
        connector: any TransportConnector = SSHTransportConnector(),
        overlays: any OverlayRouteResolver = OverlayRouteDefaults.current()
    ) {
        self.catalog = catalog
        self.editing = editing
        self.connector = connector
        self.overlays = overlays
        name = editing?.name ?? ""
        icon = editing?.icon ?? .server
        address = editing?.rexEndpoint?.editableAddress ?? ""
        overlayNetworkID = editing?.primaryRoute.overlayNetworkID
    }

    package var canSave: Bool {
        !isConnecting && !RexEndpoint.candidates(for: address).isEmpty
    }

    package var hasChanges: Bool {
        name != (editing?.name ?? "") || icon != (editing?.icon ?? .server) || changesConnection
    }

    private var changesConnection: Bool {
        address.trimmingCharacters(in: .whitespacesAndNewlines) != (editing?.rexEndpoint?.editableAddress ?? "")
            || overlayNetworkID != editing?.primaryRoute.overlayNetworkID
    }

    package func dismissSaveFailure() {
        saveFailure = nil
    }

    package func save() async -> Host.ID? {
        guard canSave else { return nil }
        failure = nil
        saveFailure = nil
        let endpoint: RexEndpoint
        if let kept = editing?.rexEndpoint, !changesConnection {
            endpoint = kept
        } else {
            isConnecting = true
            defer { isConnecting = false }
            do {
                endpoint = try await RexEndpointFinder.find(
                    among: RexEndpoint.candidates(for: address),
                    overlay: overlayNetworkID.map(overlays.route(for:)), connector: connector)
            } catch let error as TransportError {
                if error != .cancelled { failure = error }
                return nil
            } catch {
                return nil
            }
        }
        guard !Task.isCancelled else { return nil }
        do {
            return try keep(endpoint)
        } catch {
            saveFailure = error
            return nil
        }
    }

    private func keep(_ endpoint: RexEndpoint) throws -> Host.ID {
        let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        if let editing {
            try catalog.update(
                Host(
                    id: editing.id, name: name, icon: icon, rexEndpoint: endpoint,
                    overlayNetworkID: overlayNetworkID))
            return editing.id
        }
        let sameEndpoint = catalog.hosts.filter { $0.rexEndpoint == endpoint }
        let existing = sameEndpoint.first { $0.primaryRoute.overlayNetworkID == overlayNetworkID }
            ?? (endpoint.hasFullName ? sameEndpoint.first : nil)
        guard let existing else {
            let host = Host(name: name, icon: icon, rexEndpoint: endpoint, overlayNetworkID: overlayNetworkID)
            try catalog.add(host)
            return host.id
        }
        try catalog.update(
            Host(
                id: existing.id, name: existing.name, icon: existing.icon,
                rexEndpoint: endpoint, overlayNetworkID: overlayNetworkID))
        return existing.id
    }
}
