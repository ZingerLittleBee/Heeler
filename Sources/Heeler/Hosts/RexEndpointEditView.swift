import SwiftUI
import HeelerCore
import HeelerDomain

struct RexEndpointEditView: View {
    let store: HostStore
    let editing: Host

    @State private var setup: RexEndpointSetup
    @State private var saving: Task<Void, Never>?
    @Environment(\.dismiss) private var dismiss
    @Environment(OverlayNetworkStore.self) private var overlayNetworks: OverlayNetworkStore?

    init(store: HostStore, editing: Host) {
        self.store = store
        self.editing = editing
        _setup = State(initialValue: RexEndpointSetup(catalog: store, editing: editing))
    }

    var body: some View {
        NavigationStack {
            Form {
                if let failure = setup.failure {
                    failureSection(failure)
                }
                hostSection
                addressSection
            }
            .disabled(setup.isConnecting)
            .scrollDismissesKeyboard(.interactively)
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
                            .disabled(!setup.canSave || !setup.hasChanges)
                    }
                }
            }
        }
        .interactiveDismissDisabled(setup.hasChanges)
        .onDisappear { saving?.cancel() }
        .alert("Could not save the Host", isPresented: saveFailurePresented) {
            Button("OK", role: .cancel) { setup.dismissSaveFailure() }
        } message: {
            Text(setup.saveFailure.map(HostFormView.saveFailureMessage) ?? "")
        }
    }

    private var saveFailurePresented: Binding<Bool> {
        Binding(get: { setup.saveFailure != nil }, set: { if !$0 { setup.dismissSaveFailure() } })
    }

    private func failureSection(_ failure: TransportError) -> some View {
        Section {
            HStack(alignment: .firstTextBaseline, spacing: 10) {
                Image(systemName: "exclamationmark.triangle.fill")
                    .foregroundStyle(.orange)
                    .accessibilityHidden(true)
                Text(RexConnectCopy.addressFailure(failure))
            }
            .accessibilityElement(children: .combine)
            .accessibilityIdentifier("hosts.rexEndpoint.failure")
            if failure.overlayLoginURL != nil, let networkID = setup.overlayNetworkID {
                OverlaySignInButton(networkIDs: [networkID], onFinished: save)
            }
        }
    }

    private var hostSection: some View {
        Section("Host") {
            TextField("Name (optional)", text: $setup.name)
                .accessibilityIdentifier("hosts.rexEndpoint.name")
            Picker("Icon", selection: $setup.icon) {
                ForEach(HostIcon.allCases) { icon in
                    Label(icon.title, systemImage: icon.symbolName).tag(icon)
                }
            }
        }
    }

    private var addressSection: some View {
        let tailnets = overlayNetworks?.tailnets ?? []
        let selection = setup.overlayNetworkID
        let selectionIsMissing = selection != nil && !tailnets.contains { $0.id == selection }
        return Section {
            TextField("Address", text: $setup.address)
                .textContentType(.URL)
                .keyboardType(.URL)
                .autocorrectionDisabled()
                .textInputAutocapitalization(.never)
                .submitLabel(.done)
                .accessibilityIdentifier("hosts.rexEndpoint.address")
            Picker("Through", selection: $setup.overlayNetworkID) {
                Text("Tailscale App").tag(UUID?.none)
                ForEach(tailnets) { @Sendable tailnet in
                    Text(tailnets.count > 1 ? tailnet.displayName : String(localized: "Tailscale in Heeler"))
                        .tag(UUID?.some(tailnet.id))
                }
                if selectionIsMissing {
                    Text("Unavailable network").tag(selection)
                }
            }
            .accessibilityIdentifier("hosts.rexEndpoint.network")
        } header: {
            Text("Address")
        } footer: {
            if selectionIsMissing {
                Text("This Host's Tailscale network was removed from Heeler. Choose how to reach it.")
            } else if selection == nil {
                Text("The Tailscale app must be on for this Host.")
            } else {
                Text("Works without the Tailscale app, and without a VPN.")
            }
        }
    }

    private func save() {
        saving = Task {
            guard await setup.save() != nil else { return }
            dismiss()
        }
    }
}
