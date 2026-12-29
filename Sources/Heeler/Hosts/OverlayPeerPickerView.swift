import HeelerOverlay
import SwiftUI
import HeelerCore

/// "Choose from Tailnet…": the peers of the Host's Overlay Network, so a
/// Host (or its Jump Host) can be picked instead of typing its overlay
/// address. Connects the network first when it is not online.
struct OverlayPeerPickerView: View {
    let network: OverlayNetwork
    let target: OverlayPeerTarget
    /// The address the form already holds; its peer is checked.
    let chosenAddress: String
    /// Hosts that may already reach a peer, which is then tagged Host.
    let hosts: [Host]
    let fillsInNamesOnly: Bool
    let onPick: (OverlayPeerCandidate, OverlayPeerCandidate.AddressStyle) -> Void

    @State private var model: OverlayPeerPickerModel
    @State private var query = ""
    @State private var style: OverlayPeerCandidate.AddressStyle
    @Environment(\.dismiss) private var dismiss

    init(
        network: OverlayNetwork,
        target: OverlayPeerTarget,
        chosenAddress: String = "",
        model: OverlayPeerPickerModel,
        hosts: [Host] = [],
        fillsInNamesOnly: Bool = false,
        onPick: @escaping (OverlayPeerCandidate, OverlayPeerCandidate.AddressStyle) -> Void
    ) {
        self.network = network
        self.target = target
        self.chosenAddress = chosenAddress
        self.hosts = hosts
        self.fillsInNamesOnly = fillsInNamesOnly
        self.onPick = onPick
        _model = State(initialValue: model)
        _style = State(initialValue: fillsInNamesOnly ? .machineName : .ipAddress)
    }

    var body: some View {
        NavigationStack {
            content
                .navigationTitle(network.displayName)
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button("Cancel") {
                            model.cancel()
                            dismiss()
                        }
                    }
                }
        }
        .task {
            await model.load()
            // Open on the style the form's address already uses.
            if !fillsInNamesOnly,
               let chosen = OverlayPeerList.chosen(
                among: model.candidates(matching: ""), address: chosenAddress),
               let chosenStyle = OverlayPeerList.style(dialing: chosenAddress, chosen) {
                style = chosenStyle
            }
        }
        // A Try Again still connecting must not outlive the sheet.
        .onDisappear { model.cancel() }
    }

    @ViewBuilder
    private var content: some View {
        switch model.phase {
        case .loading:
            VStack(spacing: 12) {
                ProgressView()
                Text("Connecting to \(network.displayName)…")
                    .foregroundStyle(.secondary)
                Button("Stop Connecting", role: .cancel) { model.cancel() }
                    .buttonStyle(.bordered)
                    .accessibilityLabel("Stop connecting to \(network.displayName)")
                    .accessibilityHint("Stops waiting so you can type the address yourself")
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .accessibilityElement(children: .contain)
        case .failed(let failure):
            failureView(failure)
        case .cancelled:
            cancelledView
        case .loaded:
            peerList
        }
    }

    private var peerList: some View {
        let candidates = model.candidates(matching: query)
        return List {
            if OverlayPeerList.offersMachineNames(network.kind), !fillsInNamesOnly {
                Section {
                    Picker("Fill In", selection: $style) {
                        ForEach(OverlayPeerCandidate.AddressStyle.allCases) { @Sendable style in
                            Text(style.title).tag(style)
                        }
                    }
                    .pickerStyle(.segmented)
                    .accessibilityLabel("Address to fill in")
                } footer: {
                    Text(styleFooter)
                }
            }
            Section {
                if candidates.isEmpty {
                    Text(query.isEmpty ? String(localized: "No peers with an address") : String(localized: "No matching peers"))
                        .foregroundStyle(.secondary)
                } else {
                    let chosen = OverlayPeerList.chosen(
                        among: model.candidates(matching: ""), address: chosenAddress)
                    ForEach(candidates) { @Sendable candidate in
                        MainActorContent {
                            Button {
                                onPick(candidate, style)
                                dismiss()
                            } label: {
                                OverlayPeerChoiceRow(
                                    candidate: candidate, style: style,
                                    isHost: OverlayPeerList.host(
                                        for: candidate, networkID: network.id, among: hosts) != nil,
                                    isChosen: candidate.id == chosen?.id)
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
            } header: {
                Text(target == .jumpHost ? String(localized: "Choose the Jump Host") : String(localized: "Choose the Host"))
            }
        }
        .searchable(text: $query, prompt: String(localized: "Name or address"))
        .refreshable { await model.load() }
    }

    private var styleFooter: String {
        switch style {
        case .ipAddress:
            String(localized: "The IP address stays the same while the machine is in the tailnet.")
        case .machineName:
            String(localized: "The machine name is resolved through MagicDNS and follows the machine if its address changes.")
        }
    }

    private var cancelledView: some View {
        List {
            Section {
                LabeledContent("Status", value: String(localized: "Cancelled"))
                Button {
                    Task { await model.load() }
                } label: {
                    Label("Try Again", systemImage: "arrow.clockwise")
                }
            } footer: {
                Text(
                    String(localized: "Heeler stopped waiting for \(network.displayName). Choose again to connect it, or type the address yourself."))
            }
        }
    }

    private func failureView(_ failure: TransportError) -> some View {
        let loginURL = failure.overlayLoginURL.flatMap { network.acceptsLoginURL($0) ? $0 : nil }
        return List {
            Section {
                LabeledContent(
                    "Status", value: OverlayStatusCopy.summary(nil, failure: failure))
                if let explanation = OverlayStatusCopy.explanation(nil, failure: failure) {
                    Text(explanation)
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
                if let loginURL {
                    Link(destination: loginURL) {
                        Label("Sign In", systemImage: "person.badge.key")
                    }
                }
                Button {
                    Task { await model.load() }
                } label: {
                    Label("Try Again", systemImage: "arrow.clockwise")
                }
            } footer: {
                Text(
                    String(localized: "Connect or fix \(network.displayName) in Settings › Overlay Networks, or type the address yourself."))
            }
        }
    }
}

/// One peer in the picker, as a network's Machines list shows it: name,
/// the address it would fill in and how it is reached, and a Host tag when
/// a Host already reaches it. Offline peers stay choosable but are dimmed.
private struct OverlayPeerChoiceRow: View {
    let candidate: OverlayPeerCandidate
    let style: OverlayPeerCandidate.AddressStyle
    let isHost: Bool
    /// The peer the form already holds.
    let isChosen: Bool

    var body: some View {
        let reachability = OverlayStatusCopy.peerReachability(candidate.peer)
        let address = candidate.address(style) ?? ""
        HStack(spacing: 10) {
            if let isOnline = candidate.isOnline {
                Image(systemName: "circle.fill")
                    .font(.system(size: 8))
                    .foregroundStyle(isOnline ? .green : .secondary)
                    .accessibilityHidden(true)
            }
            VStack(alignment: .leading, spacing: 2) {
                Text(candidate.displayName)
                    .foregroundStyle(candidate.isOffline ? .secondary : .primary)
                Group {
                    if reachability.isEmpty {
                        Text(address).monospaced()
                    } else {
                        Text("\(Text(address).monospaced()) · \(reachability)")
                    }
                }
                .font(.footnote)
                .foregroundStyle(.secondary)
                if let network = candidate.network {
                    Text("Network \(network)")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
            }
            Spacer(minLength: 0)
            if isHost {
                Text("Host")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3)
                    .background(.fill.tertiary, in: .capsule)
            }
            if isChosen {
                Image(systemName: "checkmark")
                    .font(.body.weight(.semibold))
                    .foregroundStyle(.tint)
                    .accessibilityHidden(true)
            }
        }
        .opacity(candidate.isOffline ? 0.6 : 1)
        .contentShape(.rect)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(isChosen ? .isSelected : [])
        .accessibilityHint(hint)
    }

    private var hint: String {
        if isHost { return String(localized: "A Host already uses this machine") }
        guard let address = candidate.address(style) else {
            return String(localized: "Uses this peer as the address")
        }
        return String(localized: "Uses \(address) as the address")
    }
}
