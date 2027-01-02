import SwiftUI
import HeelerCore
import HeelerDomain

/// What the Console says of the connections to Hosts' Servers, as Host
/// detail reads it (ADR 0058).
struct HostConsoleLink {
    var statuses: [Host.ID: EventsSessionStatus] = [:]
    var standingFailures: [Host.ID: TransportError] = [:]
    /// The route each connected Server reached, by its own record's route.
    var routeIDs: [Host.ID: HostRoute.ID] = [:]
    var syncIssues: [Host.ID: String] = [:]
    /// Servers whose Reconnect press is still being served.
    var manualReconnects: Set<Host.ID> = []
    /// Dials every Server of a Host again; nil where Host detail stands
    /// outside the Console.
    var reconnect: (@MainActor @Sendable (HostMachine) async -> Void)?
    /// Dials one Server again, leaving the Host's other Servers alone.
    var retry: (@MainActor @Sendable (Host.ID) async -> Void)?

    func lookFollowUp(of machine: HostMachine) -> HostLookFollowUp {
        HostLookFollowUp(servers: machine.servers.map { (id: $0.id, status: statuses[$0.id]) })
    }

    /// A look just reached the Host: the Servers waiting on its connection
    /// dial again at once, on whichever route wins.
    @MainActor
    func redialAfterLook(at machine: HostMachine) async {
        guard let retry else { return }
        let waiting = lookFollowUp(of: machine).redials
        await withTaskGroup(of: Void.self) { group in
            for record in waiting {
                group.addTask { await retry(record) }
            }
        }
    }

    func routes(of machine: HostMachine) -> HostRoutesPresentation {
        HostRoutesPresentation(
            hostName: machine.name,
            routeCount: machine.representative.routes.count,
            servers: machine.servers.map { record in
                HostRoutesPresentation.Server(
                    routes: record.routes, status: statuses[record.id], routeID: routeIDs[record.id],
                    standingFailure: standingFailures[record.id])
            },
            isManualReconnectInFlight: machine.servers.contains { manualReconnects.contains($0.id) },
            usesCertificate: machine.representative.certificateProfileID != nil)
    }

    func stateLine(of record: Host, found: FoundServer?) -> HostServerStateLine {
        HostServerStateLine(
            found: found, status: statuses[record.id], standingFailure: standingFailures[record.id],
            syncIssue: syncIssues[record.id], usesHerdrEndpoint: record.herdrEndpoint != nil)
    }
}

struct HostRoutesSection: View {
    let routes: [HostRoute]
    let presentation: HostRoutesPresentation
    let reconnect: (@MainActor () -> Void)?
    var setRouteOff: (@MainActor (Int, Bool) -> Void)?
    var removeRoute: (@MainActor (Int) -> Void)?
    var suppressFailures: Bool = false
    var address: String?

    @Environment(OverlayNetworkStore.self) private var overlayNetworks: OverlayNetworkStore?

    var body: some View {
        Section {
            ForEach(Array(routes.enumerated()), id: \.element.id) { @Sendable item in
                MainActorContent {
                    row(item.offset, item.element)
                        .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                            routeActions(item.offset, item.element, isSwipe: true)
                        }
                        .contextMenu {
                            routeActions(item.offset, item.element, isSwipe: false)
                        }
                }
            }
        } header: {
            header
        } footer: {
            footer
        }
    }

    @ViewBuilder
    private func routeActions(_ index: Int, _ route: HostRoute, isSwipe: Bool) -> some View {
        let isLastOn = !route.isOff && routes.filter { !$0.isOff }.count <= 1
        if isSwipe {
            removeButton(index).tint(.red)
            if !isLastOn { turnOffButton(index, route).tint(.gray) }
        } else {
            if !isLastOn { turnOffButton(index, route) }
            removeButton(index)
        }
    }

    @ViewBuilder
    private func turnOffButton(_ index: Int, _ route: HostRoute) -> some View {
        if let setRouteOff {
            Button(route.isOff ? "Turn On" : "Turn Off", systemImage: "power") {
                setRouteOff(index, !route.isOff)
            }
        }
    }

    @ViewBuilder
    private func removeButton(_ index: Int) -> some View {
        if let removeRoute, routes.count > 1 {
            Button("Remove Route", systemImage: "trash", role: .destructive) { removeRoute(index) }
        }
    }

    private func row(_ index: Int, _ route: HostRoute) -> some View {
        let failure = suppressFailures || route.isOff ? nil : presentation.failures[index]
        let address = address ?? route.endpointDescription
        return HostRouteLabel(kind: HostRouteKind(route)) {
            Text(address.wrappingAtAddressSeparators)
                .font(.body.monospaced())
                .accessibilityLabel(address)
        } subtitle: {
            if let failure {
                // Over the label's secondary: the reason is why it is red.
                Text(failure).foregroundStyle(Color.errorInk)
            } else {
                Text(route.isOff ? String(localized: "Off") : description(route))
            }
        } trailing: {
            if index == presentation.inUse {
                HostRouteTag(text: String(localized: "In Use"), tint: .green)
            } else if failure != nil {
                HostRouteTag(text: String(localized: "Failed"), tint: .red)
            }
        }
    }

    private var header: some View {
        HStack {
            Text("Routes")
            if presentation.isDialing {
                ProgressView()
                    .controlSize(.mini)
                    .padding(.leading, 4)
            }
            Spacer()
            Group {
                if presentation.offersReconnect, !presentation.isDialing, let reconnect {
                    Button(action: reconnect) {
                        Text("Reconnect")
                            .frame(minWidth: 44, minHeight: 44, alignment: .trailing)
                            .contentShape(Rectangle())
                    }
                    .accessibilityIdentifier("hosts.host.reconnect")
                }
            }
            .font(.subheadline)
            .textCase(nil)
        }
    }

    @ViewBuilder
    private var footer: some View {
        switch presentation.footer {
        case .none:
            EmptyView()
        case .note(let text):
            Text(text)
        case .problem(let text):
            if !suppressFailures {
                Text(text)
                    .foregroundStyle(.errorInk)
            }
        }
    }

    /// How a route reaches the Host, under its address: `Direct`, its
    /// Overlay Network, or `via` its Jump Host.
    private func description(_ route: HostRoute) -> String {
        var parts: [String] = []
        if let networkID = route.overlayNetworkID {
            parts.append(
                overlayNetworks?.network(id: networkID)?.displayName
                    ?? String(localized: "Unavailable overlay network"))
        }
        if route.usesJumpHost {
            let jump = route.jumpAddress.trimmingCharacters(in: .whitespaces)
            let jumpEndpoint = route.jumpPort == 22 ? jump : "\(jump):\(route.jumpPort)"
            parts.append(String(localized: "via \(jumpEndpoint)"))
        }
        return parts.isEmpty ? String(localized: "Direct") : parts.joined(separator: " · ")
    }
}
