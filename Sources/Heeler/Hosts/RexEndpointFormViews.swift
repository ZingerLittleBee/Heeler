import SwiftUI
import HeelerCore
import HeelerDomain

struct RexEndpointForm: View {
    @Bindable var setup: RexEndpointSetup
    let otherHosts: [Host]
    let isEditing: Bool
    let onSubmit: @MainActor () -> Void

    @State private var isChoosingMachine = false
    @State private var isAddingNetwork = false
    @FocusState private var isAddressFocused: Bool
    @Environment(OverlayNetworkStore.self) private var overlayNetworks: OverlayNetworkStore?

    var body: some View {
        Form {
            if let failure = setup.failure {
                failureSection(failure)
            }
            if isEditing {
                hostSection
            }
            if networkLeads {
                networkSection
            }
            addressSection
            if !networkLeads {
                networkSection
            }
            if !isEditing {
                hostSection
            }
        }
        .disabled(setup.isConnecting)
        .scrollDismissesKeyboard(.interactively)
        .onAppear {
            if !isEditing, setup.address.isEmpty, !networkLeads { isAddressFocused = true }
        }
        .sheet(isPresented: $isChoosingMachine) {
            if let overlayNetworks, let network = selectedNetwork {
                OverlayPeerPickerView(
                    network: network,
                    target: .host,
                    chosenAddress: setup.address,
                    model: OverlayPeerPickerModel(store: overlayNetworks, networkID: network.id),
                    hosts: otherHosts,
                    fillsInNamesOnly: true
                ) { candidate, style in
                    choose(candidate, style: style, on: network)
                }
            }
        }
        .overlayNetworkAdder(isPresented: $isAddingNetwork) { addedID in
            if overlayNetworks?.network(id: addedID)?.kind == .tailscale {
                setup.overlayNetworkID = addedID
            }
        }
        .alert("Could not save the Host", isPresented: saveFailurePresented) {
            Button("OK", role: .cancel) { setup.dismissSaveFailure() }
        } message: {
            Text(setup.saveFailure.map(HostFormView.saveFailureMessage) ?? "")
        }
    }

    private var saveFailurePresented: Binding<Bool> {
        Binding(get: { setup.saveFailure != nil }, set: { if !$0 { setup.dismissSaveFailure() } })
    }

    private var networks: [OverlayNetwork] {
        overlayNetworks?.networks.filter { $0.kind == .tailscale } ?? []
    }

    private var networkLeads: Bool {
        !networks.isEmpty || setup.overlayNetworkID != nil
    }

    private var selectedNetwork: OverlayNetwork? {
        setup.overlayNetworkID.flatMap { id in networks.first { $0.id == id } }
    }

    private func failureSection(_ failure: TransportError) -> some View {
        let presentation = failure.presentation
        return Section {
            HStack(alignment: .firstTextBaseline, spacing: 10) {
                Image(systemName: "exclamationmark.triangle.fill")
                    .foregroundStyle(.orange)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 3) {
                    Text(presentation.summary)
                        .font(.headline)
                    if let detail = presentation.detail {
                        Text(detail.asSentence)
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                    }
                    if failure.overlayLoginURL == nil, let suggestion = presentation.recoverySuggestion {
                        Text(suggestion)
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                    }
                }
            }
            .accessibilityElement(children: .combine)
            .accessibilityIdentifier("hosts.rexEndpoint.failure")
            if failure.overlayLoginURL != nil, let networkID = setup.overlayNetworkID {
                OverlaySignInButton(networkIDs: [networkID], onFinished: onSubmit)
            }
        }
    }

    private var addressSection: some View {
        Section {
            TextField("Tailscale name or URL", text: $setup.address)
                .textContentType(.URL)
                .keyboardType(.URL)
                .autocorrectionDisabled()
                .textInputAutocapitalization(.never)
                .focused($isAddressFocused)
                .submitLabel(.done)
                .accessibilityIdentifier("hosts.rexEndpoint.address")
        } header: {
            Text("Address")
        } footer: {
            Text(
                "Enter the machine's full Tailscale name, or the address of its Rex listener when that uses another port.")
        }
    }

    private var networkSection: some View {
        let selectionIsMissing = setup.overlayNetworkID != nil && selectedNetwork == nil
        return Section {
            Picker("Network", selection: $setup.overlayNetworkID) {
                Text("Direct").tag(UUID?.none)
                ForEach(networks) { @Sendable network in
                    Text(network.displayName).tag(UUID?.some(network.id))
                }
                if selectionIsMissing {
                    Text("Unavailable network").tag(setup.overlayNetworkID)
                }
            }
            .accessibilityIdentifier("hosts.rexEndpoint.network")
            if let network = selectedNetwork {
                machineChooser(network)
            }
            if overlayNetworks != nil {
                Button {
                    isAddingNetwork = true
                } label: {
                    Label("Add Overlay Network…", systemImage: "plus")
                }
                .accessibilityIdentifier("hosts.rexEndpoint.addNetwork")
            }
        } header: {
            Text("Network")
        } footer: {
            if selectionIsMissing {
                Text("This route's overlay network was removed. Choose another network or Direct.")
            } else if setup.overlayNetworkID == nil {
                Text("Direct uses the Tailscale app on this device. Add a Tailscale network above to connect without it.")
            } else {
                Text("Heeler reaches this Host through this network without turning on a VPN.")
            }
        }
    }

    private func machineChooser(_ network: OverlayNetwork) -> some View {
        Button {
            isChoosingMachine = true
        } label: {
            if let chosen = chosenMachine(on: network) {
                LabeledContent {
                    HStack(spacing: 6) {
                        Text(chosen.displayName)
                            .foregroundStyle(.secondary)
                        Image(systemName: "chevron.right")
                            .font(.footnote.weight(.semibold))
                            .foregroundStyle(.tertiary)
                            .accessibilityHidden(true)
                    }
                } label: {
                    Text("Machine")
                        .foregroundStyle(Color.primary)
                }
            } else {
                Text(OverlayPeerList.chooseTitle(for: network.kind))
            }
        }
        .accessibilityHint("Lists the peers of \(network.displayName)")
        .accessibilityIdentifier("hosts.rexEndpoint.chooseMachine")
    }

    private func chosenMachine(on network: OverlayNetwork) -> OverlayPeerCandidate? {
        let peers = overlayNetworks?.details[network.id]?.peers ?? []
        let address = RexEndpoint.candidates(for: setup.address).first?.host ?? ""
        return OverlayPeerList.chosen(among: OverlayPeerList.candidates(from: peers), address: address)
    }

    private func choose(
        _ candidate: OverlayPeerCandidate, style: OverlayPeerCandidate.AddressStyle, on network: OverlayNetwork
    ) {
        guard let address = candidate.address(style) else { return }
        let suffix = overlayNetworks?.details[network.id]?.hostname?
            .split(separator: ".", maxSplits: 1).dropFirst().first
        if address == candidate.name, !address.contains("."), let suffix {
            setup.address = "\(address).\(suffix)"
        } else {
            setup.address = address
        }
        if setup.name.trimmingCharacters(in: .whitespaces).isEmpty, let name = candidate.name {
            setup.name = name
        }
    }

    private var hostSection: some View {
        Section {
            TextField("Name (optional)", text: $setup.name)
                .accessibilityIdentifier("hosts.rexEndpoint.name")
            Picker("Icon", selection: $setup.icon) {
                ForEach(HostIcon.allCases) { icon in
                    Label(icon.title, systemImage: icon.symbolName).tag(icon)
                }
            }
        } header: {
            Text("Host")
        } footer: {
            if !isEditing {
                Text(
                    "Terminals, typing, Agent status and New Agent work without SSH. Chat, files, worktrees, GitHub, Usage and push notifications need the machine added with its SSH login.")
            }
        }
    }
}

struct NewRexEndpointView: View {
    let catalog: HostStore
    let onAdded: @MainActor (Host.ID) -> Void

    @State private var setup: RexEndpointSetup
    @State private var connecting: Task<Void, Never>?

    init(
        catalog: HostStore, dependencies: HostOnboardingDependencies,
        onAdded: @escaping @MainActor (Host.ID) -> Void
    ) {
        self.catalog = catalog
        self.onAdded = onAdded
        _setup = State(initialValue: RexEndpointSetup(catalog: catalog, connector: dependencies.connector))
    }

    var body: some View {
        RexEndpointForm(setup: setup, otherHosts: catalog.hosts, isEditing: false, onSubmit: connect)
            .navigationTitle("Rex over Tailscale")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    if setup.isConnecting {
                        ProgressView()
                            .accessibilityLabel("Connecting…")
                    } else {
                        Button("Connect", action: connect)
                            .disabled(!setup.canSave)
                            .accessibilityIdentifier("hosts.rexEndpoint.connect")
                    }
                }
            }
            .interactiveDismissDisabled(setup.isConnecting)
            .onDisappear { connecting?.cancel() }
    }

    private func connect() {
        connecting = Task {
            guard let added = await setup.save() else { return }
            onAdded(added)
        }
    }
}

struct RexEndpointEditView: View {
    let store: HostStore
    let editing: Host

    @State private var setup: RexEndpointSetup
    @State private var saving: Task<Void, Never>?
    @Environment(\.dismiss) private var dismiss

    init(store: HostStore, editing: Host) {
        self.store = store
        self.editing = editing
        _setup = State(initialValue: RexEndpointSetup(catalog: store, editing: editing))
    }

    var body: some View {
        NavigationStack {
            RexEndpointForm(
                setup: setup, otherHosts: store.hosts.filter { $0.id != editing.id }, isEditing: true,
                onSubmit: save)
                .navigationTitle("Edit Host")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button("Cancel") { dismiss() }
                    }
                    ToolbarItem(placement: .confirmationAction) {
                        if setup.isConnecting {
                            ProgressView()
                                .accessibilityLabel("Connecting…")
                        } else {
                            Button("Save", action: save)
                                .disabled(!setup.canSave)
                        }
                    }
                }
        }
        .interactiveDismissDisabled(setup.hasChanges)
        .onDisappear { saving?.cancel() }
    }

    private func save() {
        saving = Task {
            guard await setup.save() != nil else { return }
            dismiss()
        }
    }
}
