import HeelerOverlay
import SwiftUI
import UIKit
import HeelerCore

/// Settings › Overlay Networks: the in-app Tailscale, ZeroTier, and EasyTier
/// networks and tailcat tunnels a Host can be reached through (ADRs 0021
/// and 0048). Each row has the
/// network's status and a switch that keeps it connected; signing in,
/// editing, and the network's machines are on its own screen.
struct OverlayNetworksSettingsView: View {
    let store: OverlayNetworkStore
    let onHostAdded: (Host.ID) -> Void
    @State private var isAdding = false
    @State private var deleteError: String?
    @State private var pendingDeletion: OverlayNetwork?
    /// A network just added, opened once its form has closed.
    @State private var addedNetworkID: OverlayNetwork.ID?
    @State private var opened: OpenedNetwork?

    /// A network's screen pushed from here rather than by its row's tap: one
    /// just added, or a Sign In from the list, starts at once.
    struct OpenedNetwork: Hashable {
        let id: OverlayNetwork.ID
        var startsOnAppear = false
    }

    var body: some View {
        List {
            if let loadError = store.catalogLoadError {
                Section {
                    Label(loadError.message, systemImage: "exclamationmark.triangle")
                        .foregroundStyle(.errorInk)
                }
            }
            if store.networks.isEmpty {
                if store.catalogLoadError == nil {
                    emptyState
                }
            } else {
                Section {
                    ForEach(store.networks) { @Sendable network in
                        MainActorContent {
                            OverlayNetworkRow(
                                network: network, store: store,
                                onOpen: { opened = OpenedNetwork(id: network.id) },
                                onSignIn: {
                                    opened = OpenedNetwork(id: network.id, startsOnAppear: true)
                                }
                            )
                            // No `.destructive` role: List would animate the row
                            // out while the confirmation is still up.
                            .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                                Button {
                                    pendingDeletion = network
                                } label: {
                                    Label("Delete", systemImage: "trash")
                                }
                                .tint(.red)
                            }
                        }
                    }
                } footer: {
                    Text(
                        String(localized: "Hosts connect their network on their own; the switch keeps one connected. Heeler joins without turning on a VPN, and a network stays connected only while Heeler is open."))
                }
            }
        }
        .readableColumnPage()
        .navigationTitle("Overlay Networks")
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Button {
                    isAdding = true
                } label: {
                    Label("Add Network", systemImage: "plus")
                }
                .disabled(store.catalogLoadError != nil)
            }
        }
        .confirmationDialog(
            pendingDeletion.map { String(localized: "Delete \($0.displayName)?") } ?? "",
            isPresented: Binding(
                get: { pendingDeletion != nil },
                set: { if !$0 { pendingDeletion = nil } }),
            titleVisibility: .visible,
            presenting: pendingDeletion
        ) { network in
            Button("Delete Network", role: .destructive) { delete(network) }
            Button("Cancel", role: .cancel) {}
        } message: { _ in
            Text(OverlayNetworkCopy.deleteMessage)
        }
        .alert(
            "Could not delete the network",
            isPresented: Binding(
                get: { deleteError != nil },
                set: { if !$0 { deleteError = nil } })
        ) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(deleteError ?? "")
        }
        .sheet(isPresented: $isAdding, onDismiss: {
            // Push only after the sheet has gone, or the push is dropped.
            guard let id = addedNetworkID else { return }
            addedNetworkID = nil
            opened = OpenedNetwork(id: id, startsOnAppear: true)
        }) {
            OverlayNetworkFormView(store: store) { addedNetworkID = $0 }
        }
        .navigationDestination(item: $opened) { opened in
            // A Tailscale network started here goes straight to sign-in
            // instead of waiting for another tap on its screen.
            OverlayNetworkDetailView(
                store: store, networkID: opened.id, onHostAdded: onHostAdded,
                startsOnAppear: opened.startsOnAppear)
        }
        .task {
            // Node status changes on its own (sign-in completes, peers come
            // and go); poll only while this screen is visible.
            while !Task.isCancelled {
                await store.refreshStatuses()
                try? await Task.sleep(for: .seconds(2))
            }
        }
    }

    private var emptyState: some View {
        Section {
            ContentUnavailableView {
                Label("No Networks", systemImage: OverlayKind.glyphSymbol)
            } description: {
                Text(
                    String(localized: "Reach a machine outside your local network through Tailscale, ZeroTier, EasyTier, or tailcat. Heeler joins on its own, without a VPN."))
            } actions: {
                Button("Add Network") { isAdding = true }
                    .buttonStyle(.bordered)
                    .buttonBorderShape(.capsule)
            }
        }
        .listRowBackground(Color.clear)
    }

    private func delete(_ network: OverlayNetwork) {
        do {
            try store.remove(network.id)
        } catch {
            deleteError = (error as? OverlayNetworkStoreError)?.message
                ?? String(localized: "The network could not be deleted.")
        }
    }
}

/// A network in the list: its kind, name, and status, and the switch (or
/// the step in progress) at the trailing edge. The row opens the network.
private struct OverlayNetworkRow: View {
    let network: OverlayNetwork
    let store: OverlayNetworkStore
    let onOpen: () -> Void
    let onSignIn: () -> Void

    var body: some View {
        let headline = OverlayNetworkHeadline(network: network, store: store)
        // Tailscale's own glyph says the kind; the others name it.
        let summary = network.kind == .tailscale
            ? headline.rowSummary : "\(network.kind.displayName) · \(headline.rowSummary)"
        HStack(spacing: 12) {
            Button(action: onOpen) {
                HStack(spacing: 12) {
                    OverlayKindGlyph(kind: network.kind)
                    VStack(alignment: .leading, spacing: 1) {
                        Text(network.displayName)
                            .foregroundStyle(.primary)
                        Text(summary)
                            .font(.footnote)
                            .foregroundStyle(headline.tone.textColor)
                    }
                    Spacer(minLength: 0)
                }
                .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .accessibilityElement(children: .combine)
            .accessibilityHint("Shows the network's status and machines")
            OverlayNetworkControlView(network: network, store: store, onSignIn: onSignIn)
        }
    }
}

/// The trailing control of a network's row and status: a switch that keeps
/// it connected, or the native loading button of the step in progress.
struct OverlayNetworkControlView: View {
    let network: OverlayNetwork
    let store: OverlayNetworkStore
    /// Where Sign In goes; nil shows nothing for a network without a login
    /// (its screen has its own Sign In).
    var onSignIn: (() -> Void)?
    /// Cancel while connecting; stops the Connect by default.
    var onCancel: (() -> Void)?

    var body: some View {
        let id = network.id
        switch store.control(for: network) {
        case .signIn:
            if let onSignIn {
                Button("Sign In", action: onSignIn)
                    .buttonStyle(.bordered)
                    .buttonBorderShape(.capsule)
                    .controlSize(.small)
                    .fontWeight(.semibold)
                    .accessibilityLabel("Sign in to \(network.displayName)")
            }
        case .connecting:
            OverlayActivityButton(
                title: String(localized: "Cancel"), isLoading: true,
                accessibilityLabel: String(localized: "Cancel connecting \(network.displayName)")
            ) {
                if let onCancel { onCancel() } else { store.cancelConnect(id) }
            }
            .fixedSize()
        case .signingOut:
            OverlayActivityButton(title: String(localized: "Signing Out"), isLoading: true) {}
                .fixedSize()
                .disabled(true)
        case .toggle(let isOn):
            Toggle(
                network.displayName,
                isOn: Binding(
                    get: { isOn },
                    set: { connect in
                        Task {
                            if connect {
                                await store.connect(id)
                            } else {
                                await store.disconnect(id)
                            }
                        }
                    })
            )
            .labelsHidden()
            .accessibilityHint(isOn ? String(localized: "Disconnects the network") : String(localized: "Connects the network"))
        }
    }
}

/// The kind's colored tile, as Settings shows an app or a service.
struct OverlayKindGlyph: View {
    let kind: OverlayKind
    @ScaledMetric(relativeTo: .body) private var size = 30.0

    var body: some View {
        Image(systemName: OverlayKind.glyphSymbol)
            .font(.system(size: size * 0.5, weight: .semibold))
            .foregroundStyle(.white)
            .frame(width: size, height: size)
            .background(kind.tint.gradient, in: .rect(cornerRadius: size * 0.28, style: .continuous))
            .accessibilityHidden(true)
    }
}

extension OverlayKind {
    static let glyphSymbol = "point.3.filled.connected.trianglepath.dotted"

    var tint: Color {
        switch self {
        case .tailscale: .blue
        case .zerotier: .orange
        case .easytier: .indigo
        case .tailcat: .teal
        }
    }
}

/// A network's status in words: the title and line under it at the top of
/// its screen, the few words of its row, and the badge beside them.
/// Progress (connecting, signing out) changes the words but not the badge,
/// which keeps the state the network is coming from.
@MainActor
struct OverlayNetworkHeadline: Equatable {
    var title: String
    var subtitle: String?
    var rowSummary: String
    var symbol: String
    var tone: OverlayStatusTone
    /// A Tailscale device an admin has yet to approve.
    var isAwaitingApproval = false

    /// `isStartingSignIn`: the network's screen is getting a login page to
    /// open in the browser.
    init(network: OverlayNetwork, store: OverlayNetworkStore, isStartingSignIn: Bool = false) {
        let id = network.id
        let status = store.statuses[id] ?? .stopped
        let failure = store.connectFailures[id]
        let signedOut = store.signedOut.contains(id)
        let needsSignIn = store.needsSignIn(network)
        let waitReason = OverlayWaitReason(network: network, status: status, failure: failure)
        let summary = OverlayStatusCopy.summary(
            status, failure: failure, signedOut: signedOut, needsSignIn: needsSignIn)
        symbol = OverlayStatusCopy.symbol(
            status, failure: failure, signedOut: signedOut, needsSignIn: needsSignIn)
        tone = OverlayStatusCopy.tone(
            status, failure: failure, signedOut: signedOut, needsSignIn: needsSignIn)
        if network.kind == .tailscale, case .waiting = status {
            isAwaitingApproval = true
        }

        if store.signingOut.contains(id) {
            title = String(localized: "Signing out…")
            subtitle = String(localized: "Leaving the tailnet")
            rowSummary = title
        } else if isStartingSignIn {
            title = String(localized: "Preparing sign-in…")
            subtitle = String(localized: "Your browser opens when it is ready.")
            rowSummary = title
        } else if let waitReason, waitReason != .configServerConnection {
            // Shown while a Connect still runs, too: the wait is for
            // someone else, and the step it needs is known already.
            switch waitReason {
            case .zeroTierAuthorization:
                title = String(localized: "Waiting for authorization")
                subtitle = network.zeroTierNetworkID.map {
                    String(localized: "An admin must authorize this device on \($0).")
                } ?? String(localized: "An admin must authorize this device on the network.")
            case .configServerAssignment, .configServerConnection:
                title = String(localized: "Waiting for a network")
                subtitle = String(localized: "Assign one to this device in the EasyTier console.")
            }
            rowSummary = title
            symbol = "hourglass"
            tone = .attention
        } else if store.connecting.contains(id) || status == .starting || waitReason != nil {
            title = String(localized: "Connecting…")
            if let server = network.configServerHost {
                subtitle = server
            } else {
                subtitle = network.deviceName.map { String(localized: "Joining as \($0)") }
            }
            rowSummary = title
            if waitReason != nil {
                // Still reaching the config server: nothing to do yet.
                symbol = "pause.fill"
                tone = .busy
            }
        } else if isAwaitingApproval {
            title = String(localized: "Waiting for approval")
            subtitle = network.deviceName.map {
                String(localized: "An admin must approve \($0) before it joins.")
            } ?? String(localized: "An admin must approve this device before it joins.")
            rowSummary = title
            symbol = "hourglass"
            tone = .attention
        } else if needsSignIn {
            if signedOut {
                title = String(localized: "Signed out")
                subtitle =
                    String(localized: "Hosts on \(network.displayName) stay disconnected until you sign in again.")
            } else {
                let server = network.tailscaleControlURL?.host() ?? "Tailscale"
                title = String(localized: "Sign in to \(server)")
                subtitle = String(localized: "Use the account your Host is signed in with.")
            }
            rowSummary = summary
        } else {
            let peers = status.isOnline ? store.details[id]?.peers : nil
            title = summary
            subtitle = OverlayStatusCopy.explanation(status, failure: failure)
                ?? peers.flatMap { OverlayStatusCopy.peerCount($0, kind: network.kind) }
                ?? (status == .stopped && failure == nil ? String(localized: "Connects when a Host needs it.") : nil)
            // A tunnel's path already says it is connected, and a row has
            // no room for both beside the kind's name.
            rowSummary = peers
                .flatMap { OverlayStatusCopy.shortPeerCount($0, kind: network.kind) }
                .map { network.kind == .tailcat ? $0 : "\(summary) · \($0)" } ?? summary
            let assigned = status.isOnline ? store.details[id]?.assignedNetworks ?? [] : []
            let refused = assigned.filter { $0.error != nil }
            if !refused.isEmpty {
                title = String(localized: "\(assigned.count - refused.count) of \(assigned.count) networks running")
                let names = refused.map(OverlayStatusCopy.assignedNetworkName).formatted(.list(type: .and))
                subtitle = String(localized: "\(names) can't run here.")
                rowSummary = title
                symbol = "exclamationmark"
                tone = .attention
            } else if assigned.count > 1 {
                subtitle = [String(localized: "\(assigned.count) networks"), subtitle].compactMap { $0 }
                    .joined(separator: " · ")
            }
        }
    }
}

/// What a ZeroTier or EasyTier config-server node waits for: its waiting
/// status, or the not-ready failure a Connect ended with while it waited.
enum OverlayWaitReason: Equatable {
    /// An admin has yet to authorize this ZeroTier node on the network.
    case zeroTierAuthorization
    /// The EasyTier node is still reaching its config server.
    case configServerConnection
    /// The config server has not assigned this device a network.
    case configServerAssignment

    /// What `EasyTierNode` reports while it reaches the config server.
    static let configServerConnectionDetail = "Connecting to the config server"

    init?(network: OverlayNetwork, status: OverlayNodeStatus, failure: TransportError?) {
        let detail: String
        if case .waiting(let waiting) = status {
            detail = waiting
        } else if !status.isOnline, case .overlayFailed(_, .notReady(let notReady))? = failure {
            detail = notReady
        } else {
            return nil
        }
        switch network.settings {
        case .zerotier:
            self = .zeroTierAuthorization
        case .easytierConfigServer:
            self = detail.hasPrefix(Self.configServerConnectionDetail)
                ? .configServerConnection : .configServerAssignment
        case .tailscale, .easytier, .tailcat:
            return nil
        }
    }
}

extension OverlayNetwork {
    /// The ZeroTier network ID, 16 lowercase hex digits.
    var zeroTierNetworkID: String? {
        guard case .zerotier(let networkID, _, _) = settings else { return nil }
        return networkID
    }

    /// The network in ZeroTier Central, where its admin authorizes members.
    /// nil on a custom planet, whose controller is self-hosted.
    var zeroTierCentralURL: URL? {
        guard case .zerotier(let networkID, _, .none) = settings else { return nil }
        return URL(string: "https://my.zerotier.com/network/\(networkID)")
    }

    /// The config server's host, without the account token the URL ends in.
    var configServerHost: String? {
        guard case .easytierConfigServer(let server, _, _, _) = settings else { return nil }
        return URLComponents(string: server)?.host ?? server
    }
}

/// Wording the list and a network's screen share.
enum OverlayNetworkCopy {
    static let deleteMessage =
        String(localized: "Hosts that use this network stop connecting until you choose another network for them.")
}

extension OverlayNodeStatus {
    var isOnline: Bool {
        if case .online = self { true } else { false }
    }

    /// Whether the node is up, even if not online yet: what a network's
    /// switch shows. A stopped or failed node is off.
    var isRunning: Bool {
        switch self {
        case .starting, .needsLogin, .waiting, .online: true
        case .stopped, .failed: false
        }
    }
}

/// How a network's status reads at a glance: its badge's color, and the
/// color of its row's status.
enum OverlayStatusTone: Equatable {
    case idle, busy, ok, attention, failed

    var color: Color {
        switch self {
        case .ok: .green
        case .attention: .orange
        case .failed: .red
        case .idle, .busy: .secondary
        }
    }

    /// For status text, where system orange is too light to read on white.
    var textColor: Color {
        switch self {
        case .attention: Self.attentionText
        case .failed: .errorInk
        case .idle, .busy, .ok: .secondary
        }
    }

    private static let attentionText = Color(
        uiColor: UIColor { traits in
            traits.userInterfaceStyle == .dark
                ? .systemOrange : UIColor(red: 0.78, green: 0.43, blue: 0, alpha: 1)
        })
}

/// One status vocabulary for the list row and the detail screen.
enum OverlayStatusCopy {
    /// The tone of `summary`: whether the network is up, needs the user
    /// (sign-in, approval), or failed.
    static func tone(
        _ status: OverlayNodeStatus?, failure: TransportError?, signedOut: Bool = false,
        needsSignIn: Bool = false
    ) -> OverlayStatusTone {
        if let failure {
            guard case .overlayFailed(_, let reason) = failure else { return .failed }
            switch reason {
            case .loginRequired, .signedOut, .notReady: return .attention
            default: return .failed
            }
        }
        switch status ?? .stopped {
        case .stopped: return signedOut || needsSignIn ? .attention : .idle
        case .starting: return .busy
        case .needsLogin, .waiting: return .attention
        case .online: return .ok
        case .failed: return .failed
        }
    }

    /// The status badge's symbol: what kind of state, where the tone
    /// only says how urgent.
    static func symbol(
        _ status: OverlayNodeStatus?, failure: TransportError?, signedOut: Bool = false,
        needsSignIn: Bool = false
    ) -> String {
        let signIn = "person.fill", waiting = "hourglass", failed = "exclamationmark"
        if let failure {
            guard case .overlayFailed(_, let reason) = failure else { return failed }
            switch reason {
            case .loginRequired, .signedOut: return signIn
            case .notReady: return waiting
            default: return failed
            }
        }
        switch status ?? .stopped {
        // Starting keeps the badge of a stopped network: progress shows
        // in the network's button, not here.
        case .stopped, .starting: return signedOut || needsSignIn ? signIn : "pause.fill"
        case .needsLogin: return signIn
        case .waiting: return waiting
        case .online: return "checkmark"
        case .failed: return failed
        }
    }

    /// "2 of 9 machines online" (a tailnet's peers are its machines), or
    /// "9 peers" where the overlay does not say who is online. ZeroTier
    /// roots are infrastructure, not peers.
    static func peerCount(_ peers: [OverlayPeer], kind: OverlayKind) -> String? {
        if kind == .tailcat { return tailcatPath(peers) }
        let members = members(peers, kind: kind)
        guard !members.isEmpty else { return noOtherPeers(kind: kind) }
        guard let online = onlineCount(members) else { return peerTotal(members.count, kind: kind) }
        return onlinePeers(online, of: members.count, kind: kind)
    }

    /// `peerCount` for a row beside "Connected": "2 of 9 online"; nil
    /// without peers.
    static func shortPeerCount(_ peers: [OverlayPeer], kind: OverlayKind) -> String? {
        if kind == .tailcat { return tailcatPath(peers) }
        let members = members(peers, kind: kind)
        guard !members.isEmpty else { return nil }
        guard let online = onlineCount(members) else { return peerTotal(members.count, kind: kind) }
        return String(localized: "\(online) of \(members.count) online")
    }

    /// A tailcat tunnel has one peer, its server, so how it is reached says
    /// more than a count: "Direct · 12 ms", "Relayed · 130 ms", or that it
    /// stopped answering.
    private static func tailcatPath(_ peers: [OverlayPeer]) -> String? {
        guard let server = peers.first else { return nil }
        if server.isOnline == false { return String(localized: "The server is not answering") }
        let path = peerReachability(server)
        return path.isEmpty ? nil : path
    }

    private static func members(_ peers: [OverlayPeer], kind: OverlayKind) -> [OverlayPeer] {
        kind == .zerotier ? peers.filter { !isZeroTierRoot($0) } : peers
    }

    /// A ZeroTier planet or moon: infrastructure, not a member.
    static func isZeroTierRoot(_ peer: OverlayPeer) -> Bool {
        peer.role == "planet" || peer.role == "moon"
    }

    /// A ZeroTier peer's paths, each once: the node reports one per
    /// network it shares with the peer.
    static func uniquePaths(_ peer: OverlayPeer) -> [String] {
        var seen = Set<String>()
        return peer.addresses.filter { seen.insert($0).inserted }
    }

    // What the overlay calls its peers (a tailnet's machines, a ZeroTier
    // network's members, EasyTier's peers), in whole phrases per kind and
    // count so a translation never takes the noun on its own.

    private static func noOtherPeers(kind: OverlayKind) -> String {
        switch kind {
        case .tailscale: String(localized: "No other machines yet")
        case .zerotier: String(localized: "No other members yet")
        // tailcat never gets here (`tailcatPath`); it shares the wording.
        case .easytier, .tailcat: String(localized: "No other peers yet")
        }
    }

    private static func peerTotal(_ count: Int, kind: OverlayKind) -> String {
        switch (kind, count == 1) {
        case (.tailscale, true): String(localized: "1 machine")
        case (.tailscale, false): String(localized: "\(count) machines")
        case (.zerotier, true): String(localized: "1 member")
        case (.zerotier, false): String(localized: "\(count) members")
        case (.easytier, true), (.tailcat, true): String(localized: "1 peer")
        case (.easytier, false), (.tailcat, false): String(localized: "\(count) peers")
        }
    }

    private static func onlinePeers(_ online: Int, of count: Int, kind: OverlayKind) -> String {
        switch (kind, count == 1) {
        case (.tailscale, true): String(localized: "\(online) of 1 machine online")
        case (.tailscale, false): String(localized: "\(online) of \(count) machines online")
        case (.zerotier, true): String(localized: "\(online) of 1 member online")
        case (.zerotier, false): String(localized: "\(online) of \(count) members online")
        case (.easytier, true), (.tailcat, true): String(localized: "\(online) of 1 peer online")
        case (.easytier, false), (.tailcat, false): String(localized: "\(online) of \(count) peers online")
        }
    }

    /// nil when the overlay does not say who is online.
    private static func onlineCount(_ peers: [OverlayPeer]) -> Int? {
        guard peers.allSatisfy({ $0.isOnline != nil }) else { return nil }
        return peers.filter { $0.isOnline == true }.count
    }

    /// A few words for the list row and the Status row; the network's name
    /// is already beside it. `explanation` carries the reason.
    /// `needsSignIn`: a stopped Tailscale network has no login to start
    /// with (`OverlayNetworkStore.primaryAction` is Sign In).
    static func summary(
        _ status: OverlayNodeStatus?, failure: TransportError?, signedOut: Bool = false,
        needsSignIn: Bool = false
    ) -> String {
        if let failure {
            guard case .overlayFailed(_, let reason) = failure else { return String(localized: "Failed") }
            switch reason {
            case .notConfigured: return String(localized: "Removed")
            case .catalogUnreadable: return String(localized: "Unreadable")
            case .misconfigured: return String(localized: "Misconfigured")
            case .loginRequired: return String(localized: "Needs sign-in")
            case .signedOut: return String(localized: "Signed out")
            case .notReady: return String(localized: "Not ready")
            case .startFailed: return String(localized: "Failed")
            case .unreachable, .invalidDestination: return String(localized: "Unreachable")
            case .timedOut: return String(localized: "Timed out")
            }
        }
        switch status ?? .stopped {
        case .stopped:
            if signedOut { return String(localized: "Signed out") }
            return needsSignIn ? String(localized: "Not signed in") : String(localized: "Not connected")
        case .starting: return String(localized: "Connecting…")
        case .needsLogin: return String(localized: "Needs sign-in")
        // Not the Chat approval "Waiting": an overlay waits on an admin's
        // approval or on a config server to assign it a network.
        case .waiting: return String(localized: "Waiting to join")
        case .online: return String(localized: "Connected")
        case .failed: return String(localized: "Failed")
        }
    }

    /// The reason behind `summary`, for a line of its own under Status.
    /// Worded for the network's own screen, so it never points back at
    /// Settings › Overlay Networks the way a Host's error does.
    static func explanation(_ status: OverlayNodeStatus?, failure: TransportError?) -> String? {
        if let failure {
            guard case .overlayFailed(_, let reason) = failure else {
                return failure.presentation.detail ?? failure.presentation.summary
            }
            switch reason {
            case .notConfigured, .catalogUnreadable:
                return failure.presentation.summary
            case .loginRequired:
                return String(localized: "Sign in to add this device to the tailnet.")
            case .signedOut:
                return String(localized: "Sign in to add this device to the tailnet again.")
            // The overlay's own detail leads; the advice is one key with it,
            // so the two never join as pieces localized apart.
            case .notReady(let detail):
                return String(localized: "\(detail.asSentence) If an admin must approve this device, authorize it in the network's admin console.")
            case .misconfigured(let detail):
                return String(localized: "\(detail.asSentence) Edit the network to fix it.")
            case .startFailed(let detail):
                return String(localized: "\(detail.asSentence) Check the network's settings.")
            case .unreachable(let detail), .invalidDestination(let detail):
                return detail
            case .timedOut:
                return String(localized: "The network did not answer in time.")
            }
        }
        switch status ?? .stopped {
        case .failed(let detail) where !detail.isEmpty, .waiting(let detail) where !detail.isEmpty:
            return detail.asSentence
        default:
            return nil
        }
    }

    /// "Online · Direct · 12 ms": whatever the overlay reports, in order.
    static func peerSummary(_ peer: OverlayPeer) -> String {
        var parts: [String] = []
        if let isOnline = peer.isOnline {
            parts.append(isOnline ? String(localized: "Online") : String(localized: "Offline"))
        }
        if let isDirect = peer.isDirect {
            parts.append(isDirect ? String(localized: "Direct") : String(localized: "Relayed"))
        }
        if let latency = peer.latency {
            parts.append(latencyText(latency))
        }
        return parts.joined(separator: " · ")
    }

    /// How a machine is reached, after its address: "Direct · 12 ms", or
    /// "Offline"; empty when the overlay does not say.
    static func peerReachability(_ peer: OverlayPeer) -> String {
        if peer.isOnline == false { return String(localized: "Offline") }
        var parts: [String] = []
        if let isDirect = peer.isDirect {
            parts.append(isDirect ? String(localized: "Direct") : String(localized: "Relayed"))
        }
        if let latency = peer.latency {
            parts.append(latencyText(latency))
        }
        return parts.joined(separator: " · ")
    }

    /// An assigned network's name, or its instance ID when it has none.
    static func assignedNetworkName(_ network: OverlayAssignedNetwork) -> String {
        network.name.isEmpty ? network.id : network.name
    }

    /// "IPv4" / "IPv6" where there are both, so two addresses do not both
    /// read "Address".
    static func addressTitle(_ address: String, among addresses: [String]) -> String {
        let isIPv6: (String) -> Bool = { $0.contains(":") }
        guard addresses.contains(where: isIPv6), addresses.contains(where: { !isIPv6($0) }) else {
            return String(localized: "Address")
        }
        return isIPv6(address) ? "IPv6" : "IPv4"
    }

    static func latencyText(_ latency: Duration) -> String {
        let milliseconds = latency / .milliseconds(1)
        return milliseconds < 1 ? String(localized: "<1 ms") : String(localized: "\(Int(milliseconds.rounded())) ms")
    }
}

/// A value the user may need elsewhere (an address, a node ID): tap to
/// copy, with a checkmark and a VoiceOver announcement as confirmation.
struct OverlayCopyableRow: View {
    let title: String
    let value: String
    /// Smaller type on one line, the middle elided, for a long value (a
    /// machine ID); the copy is whole.
    var isCompact = false
    @State private var copied = false

    var body: some View {
        Button {
            UIPasteboard.general.string = value
            copied = true
            AccessibilityNotification.Announcement(String(localized: "Copied")).post()
        } label: {
            LabeledContent {
                HStack(spacing: 6) {
                    Text(value)
                        .font(isCompact ? .footnote.monospaced() : .body.monospaced())
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.trailing)
                        .lineLimit(isCompact ? 1 : nil)
                        .truncationMode(.middle)
                    Image(systemName: copied ? "checkmark" : "doc.on.doc")
                        .font(.footnote)
                        .contentTransition(.symbolEffect(.replace))
                        .foregroundStyle(copied ? Color.green : Color.accentColor)
                }
            } label: {
                Text(title)
                    .foregroundStyle(.primary)
            }
            .contentShape(.rect)
        }
        // A list row, not a tinted button: only the copy symbol is accented.
        .buttonStyle(.plain)
        .accessibilityLabel("\(title), \(value)")
        .accessibilityHint(copied ? "Copied" : "Copies to the clipboard")
        .task(id: copied) {
            guard copied else { return }
            try? await Task.sleep(for: .seconds(1.5))
            copied = false
        }
    }
}

enum ZeroTierNodeIDCopy {
    static let authorizationHint =
        String(localized: "On a private network, an admin authorizes this node ID before it can join.")
}
