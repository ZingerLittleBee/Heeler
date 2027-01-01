import HeelerCore
import HeelerDomain
import HeelerOverlay
import SwiftUI

struct RexByTailscaleView: View {
    private enum Page: Hashable {
        case headscale
        case help
    }

    private enum Stage {
        case signedOut
        case approval
        case loading
        case failed(TransportError)
        case devices
    }

    private let catalog: HostStore
    private let onScan: @MainActor () -> Void
    private let onAdded: @MainActor (Host.ID) -> Void
    @State private var adder: RexAdder
    @State private var tailscale = InAppTailscale()
    @State private var path: [Page] = []
    @State private var networkID: OverlayNetwork.ID?
    @State private var address = ""
    @State private var query = ""
    @State private var showsOtherDevices = false
    @State private var isAppConnected = TailscaleApp.isConnected
    @FocusState private var isAddressFocused: Bool
    @FocusState private var isSearchFocused: Bool
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(OverlayNetworkStore.self) private var store: OverlayNetworkStore?

    init(
        catalog: HostStore, dependencies: HostOnboardingDependencies,
        onScan: @escaping @MainActor () -> Void, onAdded: @escaping @MainActor (Host.ID) -> Void
    ) {
        self.catalog = catalog
        self.onScan = onScan
        self.onAdded = onAdded
        _adder = State(initialValue: RexAdder(catalog: catalog, connector: dependencies.connector))
    }

    var body: some View {
        NavigationStack(path: $path) {
            List { sections }
                .listSectionSpacing(.compact)
                .contentMargins(.top, 8, for: .scrollContent)
                .scrollDismissesKeyboard(.interactively)
                .readableColumnPage()
                .navigationTitle(Text(verbatim: "Rex by Tailscale"))
                .navigationBarTitleDisplayMode(.inline)
                .toolbar { toolbar }
                .safeAreaInset(edge: .bottom, spacing: 0) { actionBar }
                .navigationDestination(for: Page.self) { page in
                    switch page {
                    case .headscale:
                        RexHeadscaleView { signIn(server: $0, authKey: $1) }
                    case .help:
                        RexTailscaleHelpView {
                            onScan()
                            dismiss()
                        }
                    }
                }
        }
        .task(id: network?.id) { await follow() }
        .onAppear { networkID = networkID ?? firstNetwork?.id }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active { isAppConnected = TailscaleApp.isConnected }
        }
        .onDisappear {
            adder.cancel()
            if let store { tailscale.leave(store) }
        }
        .alert("Could not save the Host", isPresented: saveFailurePresented) {
            Button("OK", role: .cancel) { adder.dismissSaveFailure() }
        } message: {
            Text(adder.saveFailure.map(HostFormView.saveFailureMessage) ?? "")
        }
    }

    private var saveFailurePresented: Binding<Bool> {
        Binding(get: { adder.saveFailure != nil }, set: { if !$0 { adder.dismissSaveFailure() } })
    }

    private var firstNetwork: OverlayNetwork? {
        guard let store else { return nil }
        return store.tailnets.first { store.isOnline($0.id) }
            ?? store.tailnets.first { !store.needsSignIn($0) } ?? store.tailnets.first
    }

    private var network: OverlayNetwork? {
        networkID.flatMap { store?.network(id: $0) } ?? firstNetwork
    }

    private var stage: Stage {
        guard let store, let network else { return .signedOut }
        switch store.statuses[network.id] {
        case .online: return store.details[network.id]?.peers == nil ? .loading : .devices
        case .waiting: return .approval
        default: break
        }
        if store.needsSignIn(network) { return .signedOut }
        guard let failure = store.connectFailures[network.id] else { return .loading }
        return .failed(failure)
    }

    @ToolbarContentBuilder
    private var toolbar: some ToolbarContent {
        ToolbarItem(placement: .cancellationAction) {
            Button("Cancel") { dismiss() }
        }
        if case .signedOut = stage, isAddressFocused {
            ToolbarItem(placement: .confirmationAction) {
                Button("Connect", action: connectToTypedAddress)
                    .modifier(GlassButtonStyleModifier(prominence: .primary))
                    .disabled(!canConnect(to: address))
            }
        }
    }

    @ViewBuilder
    private var sections: some View {
        switch stage {
        case .signedOut:
            signedOutSections
        case .approval:
            approvalSection
        case .loading:
            Section {
                HStack(spacing: 12) {
                    ProgressView()
                    Text("Looking for Rex…")
                        .foregroundStyle(.secondary)
                }
            } header: {
                networkPicker
            }
        case .failed(let failure):
            failedSection(failure)
        case .devices:
            deviceSections
        }
    }

    @ViewBuilder
    private var networkPicker: some View {
        if let store, let network, store.tailnets.count > 1 {
            HStack {
                Text("Network")
                Spacer()
                Menu {
                    Picker("Network", selection: Binding(get: { network.id }, set: { networkID = $0 })) {
                        ForEach(store.tailnets) { @Sendable tailnet in
                            Text(tailnet.displayName).tag(tailnet.id)
                        }
                    }
                } label: {
                    HStack(spacing: 4) {
                        Text(network.displayName)
                        Image(systemName: "chevron.up.chevron.down")
                            .font(.footnote.weight(.medium))
                    }
                }
                .accessibilityIdentifier("hosts.rex.network")
            }
            .font(.subheadline)
            .textCase(nil)
        }
    }

    // MARK: Signed out

    @ViewBuilder
    private var signedOutSections: some View {
        if !isAppConnected {
            Section {
                VStack(spacing: 10) {
                    Image(systemName: "point.3.connected.trianglepath.dotted")
                        .font(.system(size: 40))
                        .foregroundStyle(.tint)
                        .accessibilityHidden(true)
                    Text("Connect Straight to Rex")
                        .font(.headline)
                    Text("Sign in to Tailscale and choose your Rex. No SSH, and no VPN: only Heeler uses it.")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                }
                .frame(maxWidth: .infinity)
                .padding(.top, 12)
                .listRowBackground(Color.clear)
            } header: {
                networkPicker
            }
        }
        Section {
            TextField("Address", text: $address, prompt: Text(verbatim: "rex.example.ts.net"))
                .textContentType(.URL)
                .keyboardType(.URL)
                .autocorrectionDisabled()
                .textInputAutocapitalization(.never)
                .focused($isAddressFocused)
                .submitLabel(.go)
                .onSubmit(connectToTypedAddress)
                .disabled(adder.connecting != nil)
                .accessibilityIdentifier("hosts.rex.address")
                .onChange(of: address) { adder.forgetFailure(of: .typed) }
        } header: {
            if isAppConnected {
                HStack(spacing: 6) {
                    Image(systemName: "circle.fill")
                        .font(.system(size: 8))
                        .foregroundStyle(.green)
                        .accessibilityHidden(true)
                    Text("Tailscale app connected")
                }
            } else {
                Text("Already Using the Tailscale App")
            }
        } footer: {
            if let failure = adder.failures[.typed] {
                Text(RexConnectCopy.addressFailure(failure))
                    .foregroundStyle(.errorInk)
            } else if isAppConnected {
                Text("Tap rex in the Tailscale app to copy its full name.")
            } else {
                Text("Turn on the Tailscale app, then enter Rex's full name.")
            }
        }
        if isAppConnected {
            Section {
                Button(action: signIn) {
                    Label {
                        Text("Sign In to List Your Rex")
                    } icon: {
                        if tailscale.isStarting {
                            ProgressView()
                        } else {
                            Image(systemName: "person.badge.key")
                        }
                    }
                }
                .disabled(tailscale.isStarting)
                .accessibilityIdentifier("hosts.rex.signIn")
            } footer: {
                if let signInNote {
                    signInNote
                } else {
                    Text("iOS does not let Heeler read the devices in the Tailscale app.")
                }
            }
        }
        Section { helpLink }
    }

    private var signInNote: InAppTailscaleNote? {
        store.flatMap { tailscale.note(in: $0) }
    }

    private var helpLink: some View {
        NavigationLink(value: Page.help) {
            Text("Turn On Rex on Your Computer")
        }
        .accessibilityIdentifier("hosts.rex.help")
    }

    @ViewBuilder
    private var actionBar: some View {
        if case .signedOut = stage, !isAddressFocused {
            let isConnecting = adder.connecting == .typed
            if canConnect(to: address) || isConnecting {
                HostActionBar {
                    HostActionBarButton(
                        title: isConnecting ? String(localized: "Connecting…") : String(localized: "Connect"),
                        isBusy: isConnecting, action: connectToTypedAddress)
                        .disabled(isConnecting)
                        .accessibilityIdentifier("hosts.rex.connect")
                }
            } else if !isAppConnected, store != nil {
                HostActionBar {
                    if let signInNote {
                        signInNote
                            .font(.footnote)
                            .multilineTextAlignment(.center)
                    }
                    HostActionBarButton(
                        title: String(localized: "Sign In to Tailscale"), isBusy: tailscale.isStarting,
                        action: signIn)
                        .disabled(tailscale.isStarting)
                        .accessibilityIdentifier("hosts.rex.signIn")
                    Button("Use Headscale or an Auth Key…") { path = [.headscale] }
                        .frame(maxWidth: .infinity, minHeight: 44)
                        .accessibilityIdentifier("hosts.rex.headscale")
                }
            }
        }
    }

    // MARK: Waiting and failed

    private var approvalSection: some View {
        Section {
            HStack(spacing: 12) {
                ProgressView()
                VStack(alignment: .leading, spacing: 2) {
                    Text("Waiting for an admin to approve this device")
                    Text("Your Rex is listed here right after.")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
            }
            Button {
                if let store, let network { tailscale.switchAccount(on: network.id, in: store) }
            } label: {
                Label("Use Another Account", systemImage: "person.badge.key")
            }
        } header: {
            networkPicker
        } footer: {
            Text(
                "Your tailnet asks an admin to approve new devices. This one is listed as \(network?.deviceName ?? OverlayNetworkDraft.defaultHostname) in the Tailscale admin console.")
        }
    }

    private func failedSection(_ failure: TransportError) -> some View {
        Section {
            VStack(alignment: .leading, spacing: 4) {
                Text("Could Not Join Tailscale")
                    .font(.headline)
                if let explanation = OverlayStatusCopy.explanation(nil, failure: failure) {
                    Text(explanation)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
            }
            Button {
                if let store, let network { Task { await store.connect(network.id) } }
            } label: {
                Label("Try Again", systemImage: "arrow.clockwise")
            }
            if tailscale.networkID == network?.id {
                NavigationLink("Use Headscale or an Auth Key…", value: Page.headscale)
            }
        } header: {
            networkPicker
        }
    }

    // MARK: Devices

    private var devices: [OverlayPeerCandidate] {
        OverlayPeerList.candidates(from: network.flatMap { store?.details[$0.id]?.peers } ?? [])
    }

    private static func isRex(_ device: OverlayPeerCandidate) -> Bool {
        guard let name = device.name?.lowercased() else { return false }
        return name == "rex" || name.hasPrefix("rex-")
    }

    @ViewBuilder
    private var deviceSections: some View {
        let devices = devices
        let isSearching = !query.trimmingCharacters(in: .whitespaces).isEmpty
        Section {
            searchField
            if isSearching {
                searchResults(devices)
            }
        } header: {
            networkPicker
        }
        if !isSearching {
            let rex = devices.filter(Self.isRex)
            let others = devices.filter { !Self.isRex($0) }
            Section {
                if rex.isEmpty {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("No Rex Found")
                            .font(.headline)
                        Text("No device named rex is on this tailnet. Turn it on on your computer, and it shows up here.")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                    }
                }
                ForEach(rex) { @Sendable device in
                    MainActorContent { row(device) }
                }
                helpLink
            } footer: {
                if rex.count > 1 {
                    Text("Each computer's Rex is a device of its own. If you cannot tell them apart, scan the code on that computer.")
                }
            }
            if !others.isEmpty {
                otherDevices(others)
            }
        }
    }

    private var searchField: some View {
        HStack(spacing: 8) {
            Image(systemName: "magnifyingglass")
                .foregroundStyle(.secondary)
                .accessibilityHidden(true)
            TextField("Search or enter an address", text: $query)
                .keyboardType(.URL)
                .autocorrectionDisabled()
                .textInputAutocapitalization(.never)
                .focused($isSearchFocused)
                .submitLabel(.go)
                .onSubmit {
                    if OverlayPeerList.filter(devices, query: query).isEmpty { connectToSearchedAddress() }
                }
                .onChange(of: query) { adder.forgetFailure(of: .typed) }
                .accessibilityIdentifier("hosts.rex.search")
            if !query.isEmpty {
                Button {
                    query = ""
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Clear")
            }
        }
        .disabled(adder.connecting != nil)
    }

    @ViewBuilder
    private func searchResults(_ devices: [OverlayPeerCandidate]) -> some View {
        let matches = OverlayPeerList.filter(devices, query: query)
        if !matches.isEmpty {
            ForEach(matches) { @Sendable device in
                MainActorContent { row(device) }
            }
        } else if canConnect(to: query) {
            Button(action: connectToSearchedAddress) {
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Connect to This Address")
                        if adder.connecting == .typed {
                            Text("Connecting…")
                                .font(.footnote)
                                .foregroundStyle(Color.secondary)
                        } else if let failure = adder.failures[.typed] {
                            Text(RexConnectCopy.addressFailure(failure))
                                .font(.footnote)
                                .foregroundStyle(.errorInk)
                        } else {
                            Text(verbatim: query.trimmingCharacters(in: .whitespaces))
                                .font(.footnote.monospaced())
                                .foregroundStyle(Color.secondary)
                        }
                    }
                    Spacer(minLength: 0)
                    if adder.connecting == .typed {
                        ProgressView()
                    } else {
                        Image(systemName: "arrow.right")
                            .accessibilityHidden(true)
                    }
                }
            }
            .disabled(adder.connecting != nil)
            .accessibilityIdentifier("hosts.rex.connectTyped")
        } else {
            Text("No matching devices")
                .foregroundStyle(.secondary)
        }
    }

    private func otherDevices(_ others: [OverlayPeerCandidate]) -> some View {
        Section {
            Button {
                withAnimation(reduceMotion ? nil : .snappy) { showsOtherDevices.toggle() }
            } label: {
                HStack(spacing: 6) {
                    Text("Other Devices")
                        .foregroundStyle(Color.primary)
                    Spacer()
                    Text(others.count, format: .number)
                        .foregroundStyle(.secondary)
                    Image(systemName: "chevron.right")
                        .font(.footnote.weight(.semibold))
                        .foregroundStyle(.tertiary)
                        .rotationEffect(.degrees(showsOtherDevices ? 90 : 0))
                        .accessibilityHidden(true)
                }
                .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .accessibilityValue(showsOtherDevices ? Text("Expanded") : Text("Collapsed"))
            .accessibilityIdentifier("hosts.rex.others")
            if showsOtherDevices {
                ForEach(others) { @Sendable device in
                    MainActorContent { row(device) }
                }
            }
        } footer: {
            if others.contains(where: { adder.failures[.device($0.id)] != nil }) {
                Text("Only Rex connects here. Add Herdr, Herdr Core and Tmux with SSH.")
            } else {
                Text("If Rex's device was renamed, look for it here.")
            }
        }
    }

    private func row(_ device: OverlayPeerCandidate) -> some View {
        let target = RexAdder.Target.device(device.id)
        let isRex = Self.isRex(device)
        let isHost = network.map { network in
            OverlayPeerList.host(for: device, networkID: network.id, among: catalog.hosts.filter { !$0.usesSSH })
                != nil
        } ?? false
        return Button {
            connect(to: device)
        } label: {
            RexDeviceRow(
                device: device, isHost: isHost,
                progress: adder.connecting == target
                    ? (isRex ? String(localized: "Connecting…") : String(localized: "Looking for Rex…")) : nil,
                failure: adder.failures[target].map {
                    RexConnectCopy.deviceFailure($0, isRex: isRex, isOffline: device.isOffline)
                })
        }
        .buttonStyle(.plain)
        .disabled(adder.connecting != nil)
        .opacity(adder.connecting == nil || adder.connecting == target ? 1 : 0.4)
        .accessibilityIdentifier("hosts.rex.device.\(device.displayName)")
    }

    // MARK: Actions

    private func follow() async {
        guard let store, let id = network?.id else { return }
        await store.refreshStatus(id)
        if let network = store.network(id: id), !store.needsSignIn(network), !store.isOnline(id) {
            await store.connect(id)
        }
        while !Task.isCancelled {
            try? await Task.sleep(for: .seconds(2))
            await store.refreshStatus(id)
        }
    }

    private func signIn() {
        guard let store else { return }
        tailscale.signIn(to: network?.id, in: store)
        networkID = tailscale.networkID
    }

    private func signIn(server: URL?, authKey: String?) {
        guard let store else { return }
        try? tailscale.signIn(server: server, authKey: authKey, in: store)
        networkID = tailscale.networkID
        path = []
    }

    private func canConnect(to text: String) -> Bool {
        text.contains(where: { $0 == "." || $0 == ":" }) && !RexEndpoint.candidates(for: text).isEmpty
    }

    private func connect(to device: OverlayPeerCandidate) {
        guard let network else { return }
        let address: String
        if let name = device.name, let domain = store?.tailnetDomain(of: network.id) {
            address = "\(name).\(domain)"
        } else {
            address = device.address(.machineName) ?? ""
        }
        isSearchFocused = false
        adder.connect(.device(device.id), to: address, over: network.id, onAdded: finish)
    }

    private func connectToSearchedAddress() {
        guard canConnect(to: query) else { return }
        isSearchFocused = false
        adder.connect(.typed, to: query, over: network?.id, onAdded: finish)
    }

    private func connectToTypedAddress() {
        guard canConnect(to: address) else { return }
        isAddressFocused = false
        adder.connect(.typed, to: address, over: nil, onAdded: finish)
    }

    private func finish(_ added: Host.ID) {
        dismiss()
        onAdded(added)
    }
}

private struct RexDeviceRow: View {
    let device: OverlayPeerCandidate
    let isHost: Bool
    let progress: String?
    let failure: String?

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: "circle.fill")
                .font(.system(size: 8))
                .foregroundStyle(device.isOffline ? Color.secondary : .green)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(device.displayName)
                    .foregroundStyle(device.isOffline ? .secondary : .primary)
                subtitle
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
            Spacer(minLength: 0)
            if progress != nil {
                ProgressView()
            } else if isHost {
                Text("Host")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3)
                    .background(.fill.tertiary, in: .capsule)
            }
        }
        .contentShape(.rect)
        .accessibilityElement(children: .combine)
        .accessibilityHint(isHost ? Text("A Host already uses this machine") : Text("Connects to Rex on this device"))
    }

    @ViewBuilder
    private var subtitle: some View {
        if let progress {
            Text(progress)
        } else if let failure {
            Text(failure)
                .foregroundStyle(.errorInk)
        } else {
            let address = Text(device.address(.ipAddress) ?? "").monospaced()
            let reachability = OverlayStatusCopy.peerReachability(device.peer)
            if reachability.isEmpty {
                address
            } else {
                Text("\(address) · \(reachability)")
            }
        }
    }
}

private struct RexHeadscaleView: View {
    let onSignIn: (URL?, String?) -> Void
    @State private var draft = OverlayNetworkDraft()

    var body: some View {
        Form {
            Section {
                LabeledContent("Server") {
                    TextField("Server", text: $draft.controlURL, prompt: Text(verbatim: "https://headscale.example.com"))
                        .multilineTextAlignment(.trailing)
                        .textContentType(.URL)
                        .keyboardType(.URL)
                        .autocorrectionDisabled()
                        .textInputAutocapitalization(.never)
                        .submitLabel(.next)
                        .accessibilityIdentifier("hosts.rex.headscale.server")
                }
                LabeledContent("Auth Key") {
                    SecureField("Auth Key", text: $draft.secret, prompt: Text("Optional"))
                        .multilineTextAlignment(.trailing)
                        .autocorrectionDisabled()
                        .textInputAutocapitalization(.never)
                        .submitLabel(.go)
                        .onSubmit(signIn)
                        .accessibilityIdentifier("hosts.rex.headscale.key")
                }
            } footer: {
                if draft.controlURLIsValid {
                    Text("Leave the server blank for a Tailscale account. With an auth key, no sign-in page opens.")
                } else {
                    Text("Enter an https URL, such as https://headscale.example.com.")
                        .foregroundStyle(.errorInk)
                }
            }
        }
        .navigationTitle("Headscale or Auth Key")
        .navigationBarTitleDisplayMode(.inline)
        .safeAreaInset(edge: .bottom, spacing: 0) {
            HostActionBar {
                HostActionBarButton(title: String(localized: "Sign In"), action: signIn)
                    .disabled(!canSignIn)
                    .accessibilityIdentifier("hosts.rex.headscale.signIn")
            }
        }
    }

    private var canSignIn: Bool {
        draft.controlURLIsValid && (draft.controlURLValue != nil || draft.secretUpdate != nil)
    }

    private func signIn() {
        guard canSignIn else { return }
        let key = draft.secretUpdate
        draft.secret = ""
        onSignIn(draft.controlURLValue, key)
    }
}
