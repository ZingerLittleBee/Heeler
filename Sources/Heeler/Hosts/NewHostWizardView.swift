import SwiftUI
import UIKit
import HeelerCore
import HeelerDomain

/// Add Host as three steps in one sheet (ADR 0047): Connect, Trust, Servers.
/// A step that fails stays where it is with what was typed, and the Host is
/// saved on the last one, already reached and trusted.
struct NewHostWizardView: View {
    let catalog: HostStore
    let discoveries: HostServerDiscoveryStore
    /// Called with a record of the Host once it is in the catalog and the
    /// sheet is on its way out, for the list to point at its row.
    let onAdded: @MainActor (Host.ID) -> Void

    private let dependencies: HostOnboardingDependencies
    @State private var wizard: NewHostWizard
    @State private var path: [Page] = []
    @State private var isFindingLocalMachine = false
    @State private var setupGuideBackend: HostSetupBackend?
    @State private var didCopyCommand = false
    @State private var didCopyDeviceKey = false
    @State private var isFailureDetailExpanded = false
    @State private var savedMember: Host.ID?
    @State private var isKeyboardVisible = false
    @FocusState private var focusedField: ConnectField?
    @FocusState private var isPasswordFocused: Bool
    @Environment(\.dismiss) private var dismiss
    @Environment(OverlayNetworkStore.self) private var overlayNetworks: OverlayNetworkStore?

    private enum Page: Hashable {
        case route(HostRouteDraft.ID)
        case rexEndpoint
    }

    private enum ConnectField: Hashable {
        case address
        case user
    }

    init(
        catalog: HostStore,
        discoveries: HostServerDiscoveryStore,
        dependencies: HostOnboardingDependencies,
        prefill: HostDraft? = nil,
        preferredServer: HostServerKey? = nil,
        onAdded: @escaping @MainActor (Host.ID) -> Void
    ) {
        self.catalog = catalog
        self.discoveries = discoveries
        self.dependencies = dependencies
        self.onAdded = onAdded
        _wizard = State(
            initialValue: NewHostWizard(
                catalog: catalog,
                dependencies: dependencies,
                prefill: prefill,
                preferredServer: preferredServer))
    }

    /// Add Host from the step `wizard` is on: Scan to Pair hands over one that
    /// has already looked for the paired machine's Servers (ADR 0057).
    init(
        wizard: NewHostWizard,
        catalog: HostStore,
        discoveries: HostServerDiscoveryStore,
        dependencies: HostOnboardingDependencies,
        onAdded: @escaping @MainActor (Host.ID) -> Void
    ) {
        self.catalog = catalog
        self.discoveries = discoveries
        self.dependencies = dependencies
        self.onAdded = onAdded
        _wizard = State(initialValue: wizard)
    }

    var body: some View {
        NavigationStack(path: $path) {
            form
                .navigationTitle("New Host")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) { leadingButton }
                    if isKeyboardVisible {
                        ToolbarItem(placement: .confirmationAction) { keyboardConfirmationButton }
                    }
                }
                .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillShowNotification)) { _ in
                    isKeyboardVisible = true
                }
                .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillHideNotification)) { _ in
                    isKeyboardVisible = false
                }
                .onChange(of: path) { _, newPath in
                    if !newPath.isEmpty { dismissKeyboard() }
                }
                .navigationDestination(for: Page.self) { page in
                    switch page {
                    case .route(let routeID):
                        HostRouteFormView(
                            draft: Bindable(wizard).draft, routeID: routeID, otherHosts: catalog.hosts)
                    case .rexEndpoint:
                        NewRexEndpointView(catalog: catalog, dependencies: dependencies) { added in
                            close(pointingAt: added)
                        }
                    }
                }
        }
        // Past the first step a swipe would throw away a trusted key or a
        // finished look without a word.
        .interactiveDismissDisabled(wizard.step != .connect || wizard.isConnecting)
        .task {
            if !wizard.address.isEmpty, wizard.draft.username.isEmpty { focusedField = .user }
        }
        .onDisappear {
            Task { await wizard.close() }
        }
    }

    /// The steps and their sheets, apart from `body`'s chain, which stays
    /// under Xcode 26.6's type-checking limit.
    private var form: some View {
        Form {
            Section {
                NewHostWizardSteps(current: wizard.step)
                    .listRowInsets(EdgeInsets())
                    .listRowBackground(Color.clear)
            }
            switch wizard.step {
            case .connect: connectSections
            case .trust: trustSections
            case .servers: serversSections
            }
        }
        .listSectionSpacing(.compact)
        .scrollDismissesKeyboard(.interactively)
        .contentMargins(.top, 4, for: .scrollContent)
        .contentMargins(.bottom, 24, for: .scrollContent)
        .background(
            KeyboardDismissTapInstaller(isEnabled: isKeyboardVisible) {
                dismissKeyboard()
            }
        )
        .safeAreaInset(edge: .bottom, spacing: 0) {
            if !isKeyboardVisible {
                actionBar
            }
        }
        .localMachinePicker(isPresented: $isFindingLocalMachine) { machine in
            if let routeID = wizard.draft.routes.first?.id {
                wizard.draft.applyDiscoveredMachine(machine, toRoute: routeID)
            }
        }
        .sheet(item: $setupGuideBackend) { backend in
            NavigationStack {
                HostSetupGuideView(
                    initialBackend: backend,
                    initialPlatform: wizard.scan?.isNativeWindows == true ? .windows : .macOS,
                    alreadyConnected: true,
                    onClose: { setupGuideBackend = nil })
            }
        }
        .alert("Could Not Finish", isPresented: saveFailurePresented) {
            Button("OK", role: .cancel) {
                dismissSaveFailureAlert()
            }
        } message: {
            Text(wizard.saveFailure ?? "")
        }
    }

    private var saveFailurePresented: Binding<Bool> {
        Binding(
            get: { wizard.saveFailure != nil },
            set: { isPresented in
                if !isPresented {
                    dismissSaveFailureAlert()
                }
            })
    }

    private func dismissSaveFailureAlert() {
        wizard.dismissSaveFailure()
        if let savedMember {
            self.savedMember = nil
            close(pointingAt: savedMember)
        }
    }

    @ViewBuilder
    private var leadingButton: some View {
        switch wizard.step {
        case .connect, .servers:
            Button("Cancel") { dismiss() }
        case .trust:
            Button("Back") { wizard.backToConnect() }
        }
    }

    @ViewBuilder
    private var keyboardConfirmationButton: some View {
        switch wizard.step {
        case .connect:
            Button(wizard.failure != nil ? String(localized: "Try Again") : String(localized: "Connect")) {
                connect()
            }
            .modifier(GlassButtonStyleModifier(prominence: .primary))
            .disabled(!wizard.canConnect || wizard.isConnecting)
        case .servers:
            Button("Save") {
                dismissKeyboard()
                finish()
            }
            .modifier(GlassButtonStyleModifier(prominence: .primary))
            .disabled(wizard.isSaving || wizard.isScanningAgain)
        case .trust:
            EmptyView()
        }
    }

    // MARK: Connect

    @ViewBuilder
    private var connectSections: some View {
        @Bindable var wizard = wizard
        if let failure = wizard.failure {
            let failureCopy = HostFailureCopy.make(
                for: failure,
                authMethod: wizard.draft.authMethod,
                usesCertificate: wizard.draft.certificateProfileID != nil,
                isWizard: true)
            Section {
                VStack(alignment: .leading, spacing: 8) {
                    HStack(alignment: .firstTextBaseline, spacing: 10) {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .foregroundStyle(.orange)
                            .accessibilityHidden(true)
                        VStack(alignment: .leading, spacing: 3) {
                            Text(failure.summary)
                                .font(.headline)
                            Text(failureCopy.brief)
                                .font(.subheadline)
                                .foregroundStyle(.secondary)
                        }
                    }
                    .accessibilityElement(children: .combine)
                    .accessibilityIdentifier("hosts.wizard.failure")

                    if let detail = failureCopy.detail {
                        if isFailureDetailExpanded {
                            Text(detail)
                                .font(.footnote)
                                .foregroundStyle(.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                                .transition(.opacity)
                                .accessibilityIdentifier("hosts.wizard.failure.detail")
                        }
                        Button {
                            withAnimation(.snappy(duration: 0.22)) {
                                isFailureDetailExpanded.toggle()
                            }
                        } label: {
                            HStack(spacing: 4) {
                                Text(isFailureDetailExpanded ? "Hide Details" : "Details")
                                Image(systemName: isFailureDetailExpanded ? "chevron.up" : "chevron.down")
                                    .font(.caption.weight(.semibold))
                            }
                            .font(.subheadline)
                            .foregroundStyle(Color.secondary)
                        }
                        .buttonStyle(.borderless)
                        .accessibilityIdentifier("hosts.wizard.failure.toggleDetails")
                    }
                }
                .padding(.vertical, 2)

                if HostFailureCopy.isAuthenticationFailure(failure) {
                    if wizard.draft.authMethod == .deviceKey, let keyLine = devicePublicKeyLine {
                        Button {
                            UIPasteboard.general.string = keyLine
                            didCopyDeviceKey = true
                        } label: {
                            if didCopyDeviceKey {
                                HStack {
                                    Text("Copied")
                                    Spacer()
                                    Image(systemName: "checkmark")
                                        .font(.footnote.weight(.semibold))
                                }
                            } else {
                                Text("Copy Device Key")
                            }
                        }
                        .accessibilityIdentifier("hosts.wizard.failure.copyDeviceKey")
                    }
                    if wizard.draft.authMethod != .password {
                        Button("Switch to Password") {
                            wizard.draft.authMethod = .password
                            isPasswordFocused = true
                        }
                        .accessibilityIdentifier("hosts.wizard.failure.switchToPassword")
                    }
                }
                if failure.overlayLoginURL != nil {
                    OverlaySignInButton(
                        networkIDs: wizard.draft.routes.compactMap(\.overlayNetworkID), onFinished: connect)
                }
            }
        }
        Section {
            HStack {
                TextField("Address", text: $wizard.draft.address)
                    .textContentType(.URL)
                    .autocorrectionDisabled()
                    .textInputAutocapitalization(.never)
                    .focused($focusedField, equals: .address)
                    .submitLabel(.next)
                    .onSubmit { focusedField = .user }
                    .accessibilityIdentifier("hosts.wizard.address")
                Button {
                    isFindingLocalMachine = true
                } label: {
                    Image(systemName: "wifi")
                }
                .buttonStyle(.borderless)
                .accessibilityLabel("Find on Local Network")
            }
            TextField("User", text: $wizard.draft.username)
                .textContentType(.username)
                .autocorrectionDisabled()
                .textInputAutocapitalization(.never)
                .focused($focusedField, equals: .user)
                .submitLabel(wizard.draft.authMethod == .password ? .next : .go)
                .onSubmit {
                    if wizard.draft.authMethod == .password {
                        focusedField = nil
                        isPasswordFocused = true
                    } else if wizard.canConnect {
                        focusedField = nil
                        connect()
                    }
                }
                .accessibilityIdentifier("hosts.wizard.user")
            if let routeID = wizard.draft.routes.first?.id {
                NavigationLink(value: Page.route(routeID)) {
                    Text("More Options")
                }
            }
            NavigationLink(value: Page.rexEndpoint) {
                Text("Use Rex over Tailscale Instead")
            }
            .accessibilityIdentifier("hosts.wizard.rexEndpoint")
        } header: {
            Text("Address")
        } footer: {
            Text(moreOptionsHint)
        }
        .disabled(wizard.isConnecting)

        HostAuthenticationSection(
            authMethod: $wizard.draft.authMethod, password: $wizard.draft.password,
            passwordPrompt: String(localized: "Password"),
            isPasswordFocused: $isPasswordFocused,
            passwordSubmitLabel: .go,
            onPasswordSubmit: {
                isPasswordFocused = false
                if wizard.canConnect { connect() }
            },
            certificateProfileID: SSHCertificateProfileStore.shared.profiles.isEmpty
                ? nil : $wizard.draft.certificateProfileID
        )
        .disabled(wizard.isConnecting)
    }

    /// What More Options holds, naming the port the route uses now and the
    /// Overlay Network or Jump Host it already goes through.
    private var moreOptionsHint: String {
        let route = wizard.draft.primaryRoute
        var parts = [String(localized: "Port \(route.port).")]
        if let networkID = route.overlayNetworkID {
            if let network = overlayNetworks?.network(id: networkID) {
                parts.append(String(localized: "Over overlay network “\(network.displayName)”."))
            } else {
                parts.append(String(localized: "Over an overlay network that no longer exists."))
            }
        }
        if route.usesJumpHost {
            parts.append(String(localized: "Through the Jump Host \(route.jumpAddress)."))
        }
        if parts.count == 1 {
            parts.append(String(localized: "Add a Jump Host or an overlay network under More Options."))
        }
        return parts.joinedAsSentences()
    }

    // MARK: Trust

    @ViewBuilder
    private var trustSections: some View {
        if let candidate = wizard.candidate {
            Section {
                VStack(spacing: 10) {
                    Image(systemName: "lock.shield")
                        .font(.system(size: 40))
                        .foregroundStyle(.tint)
                        .accessibilityHidden(true)
                    Text("Trust this Host?")
                        .font(.title3.weight(.semibold))
                    Text(
                        "First connection to \(candidate.host):\(String(candidate.port)). Verify the fingerprint matches the Host's key before trusting.")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 8)
                .listRowBackground(Color.clear)
            }
            Section {
                // One line: a wrapped fingerprint gains hyphens that are not
                // in it.
                Text(candidate.fingerprint.displayString)
                    .font(.callout.monospaced())
                    .lineLimit(1)
                    .minimumScaleFactor(0.5)
                    .textSelection(.enabled)
                    .accessibilityIdentifier("hosts.wizard.fingerprint")
                Button {
                    UIPasteboard.general.string = candidate.fingerprint.printCommand
                    didCopyCommand = true
                } label: {
                    Label {
                        Text(didCopyCommand ? "Copied" : "Copy the Command That Prints It")
                    } icon: {
                        // The tall two-page glyph otherwise outgrows the text.
                        Image(systemName: didCopyCommand ? "checkmark" : "doc.on.doc")
                            .font(.footnote)
                    }
                }
            } header: {
                Text("Key Fingerprint")
            } footer: {
                Text("Run the command on the Host and compare what it prints with this fingerprint.")
            }
        }
    }

    // MARK: Servers

    @ViewBuilder
    private var serversSections: some View {
        @Bindable var wizard = wizard
        if let scan = wizard.scan {
            if scan.servers.isEmpty {
                Section {
                    VStack(alignment: .leading, spacing: 3) {
                        Text("No servers found yet")
                        Text(lookedForLine(scan))
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                    }
                    .accessibilityElement(children: .combine)
                } header: {
                    Text("Servers on \(wizard.address)")
                        .textCase(nil)
                }
                Section {
                    ForEach(scan.missing, id: \.kind) { @Sendable missing in
                        MainActorContent {
                            if let backend = HostSetupBackend(serverKind: missing.kind) {
                                Button {
                                    setupGuideBackend = backend
                                } label: {
                                    LabeledContent {
                                        Text("Setup Guide")
                                            .foregroundStyle(.tint)
                                    } label: {
                                        VStack(alignment: .leading, spacing: 2) {
                                            Text(missing.kind.displayName)
                                                .foregroundStyle(Color.primary)
                                            if let note = missing.note {
                                                Text(note)
                                                    .font(.footnote)
                                                    .foregroundStyle(.secondary)
                                            }
                                        }
                                    }
                                }
                            } else {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(missing.kind.displayName)
                                    if let note = missing.note {
                                        Text(note)
                                            .font(.footnote)
                                            .foregroundStyle(.secondary)
                                    }
                                }
                                .accessibilityElement(children: .combine)
                            }
                        }
                    }
                } header: {
                    Text("Set One Up")
                } footer: {
                    Text("Install or start a server (Herdr, Tmux, or Rex) on the Host, then scan again.")
                }
            } else {
                Section {
                    ForEach(scan.servers) { @Sendable server in
                        MainActorContent { serverRow(server) }
                    }
                } header: {
                    Text("Servers on \(wizard.address)")
                        .textCase(nil)
                } footer: {
                    if let existing = wizard.existing, wizard.replacesTrustedKey {
                        Text(
                            "\(existing.name) is already in Heeler. Checked servers are turned on there. Its host key changed, and the key from the Pairing Code replaces the one trusted before.")
                    } else if let existing = wizard.existing {
                        Text("\(existing.name) is already in Heeler. Checked servers are turned on there.")
                    } else {
                        Text(
                            "Servers are Herdr, Tmux, or Rex instances on this machine. Checked servers bring their Agents into Heeler; the rest stay switched off.")
                    }
                }
            }
            // A Host that is in the catalog keeps the name it has.
            if wizard.existing == nil {
                Section("Name") {
                    TextField("Name (optional)", text: $wizard.draft.name)
                        .accessibilityIdentifier("hosts.wizard.name")
                }
            }
            if !scan.savedMachines.isEmpty {
                Section {
                    ForEach(scan.savedMachines) { @Sendable savedMachine in
                        MainActorContent {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(savedMachine.displayName)
                                Text(savedMachineSubtitle(savedMachine))
                                    .font(.subheadline)
                                    .foregroundStyle(.secondary)
                            }
                            .accessibilityElement(children: .combine)
                        }
                    }
                } header: {
                    Text("Saved Machines")
                } footer: {
                    if wizard.draft.routes.allSatisfy(\.usesJumpHost) {
                        Text(
                            "This Host connects through a Jump Host, so its herdr saved machines cannot be added through it."
                        )
                    } else {
                        Text(
                            "After saving this Host, open it to add these herdr saved machines through it as a Jump Host."
                        )
                    }
                }
                .accessibilityIdentifier("hosts.wizard.savedMachines")
            }
        }
    }

    private func savedMachineSubtitle(_ savedMachine: HerdrSavedMachine) -> String {
        var parts = [savedMachine.target]
        if let session = savedMachine.session {
            parts.append(session)
        }
        if !savedMachine.enabled {
            parts.append(String(localized: "Disabled"))
        }
        return parts.joined(separator: " · ")
    }

    private func serverRow(_ server: FoundServer) -> some View {
        // On already, on a Host that is in the catalog: nothing here turns it off.
        let isOn = wizard.isAlreadyOn(server.key)
        let isChecked = isOn || wizard.checked.contains(server.key)
        return Button {
            if isChecked {
                wizard.checked.remove(server.key)
            } else {
                wizard.checked.insert(server.key)
            }
        } label: {
            HStack(spacing: 12) {
                Image(systemName: isChecked ? "checkmark.circle.fill" : "circle")
                    .font(.title3)
                    .foregroundStyle(isChecked && !isOn ? AnyShapeStyle(.tint) : AnyShapeStyle(.tertiary))
                VStack(alignment: .leading, spacing: 2) {
                    Text(server.key.label)
                        .foregroundStyle(isOn ? Color.secondary : Color.primary)
                    Text(isOn ? String(localized: "Already on") : server.stateLine)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
                Spacer(minLength: 0)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(isOn)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(isChecked ? .isSelected : [])
        .accessibilityIdentifier("hosts.wizard.server.\(server.key.kind.rawValue).\(server.key.name)")
    }

    /// `Heeler looked for Herdr TUI, herdr-core and tmux.`
    private func lookedForLine(_ scan: HostServerScan) -> String {
        let kinds = scan.missing.map(\.kind.displayName)
        return String(localized: "Heeler looked for \(kinds.formatted(.list(type: .and))).")
    }

    // MARK: Actions

    private var actionBar: some View {
        VStack(spacing: 6) {
            switch wizard.step {
            case .connect:
                if wizard.failure != nil, !wizard.isConnecting {
                    primary(String(localized: "Try Again"), isEnabled: wizard.canConnect) { connect() }
                    // A Host that is in the catalog is saved already.
                    if wizard.existing == nil {
                        secondary(String(localized: "Save Without Connecting"), isEnabled: wizard.canConnect) { finish() }
                    }
                } else {
                    primary(
                        wizard.isConnecting ? String(localized: "Connecting…") : String(localized: "Connect"),
                        isBusy: wizard.isConnecting, isEnabled: wizard.canConnect
                    ) { connect() }
                }
            case .trust:
                if wizard.isLookingAfterTrust {
                    primary(String(localized: "Looking for servers…"), isBusy: true, isEnabled: false) {}
                } else {
                    primary(String(localized: "Trust and Continue")) {
                        // The next key, a Jump Host's then the Host's, has its own command.
                        didCopyCommand = false
                        wizard.trust()
                    }
                    secondary(String(localized: "Don't Trust")) {
                        wizard.declineTrust()
                        dismiss()
                    }
                }
            case .servers:
                if wizard.scan?.servers.isEmpty == true {
                    primary(
                        wizard.isScanningAgain
                            ? String(localized: "Looking for servers…") : String(localized: "Scan Again"),
                        isBusy: wizard.isScanningAgain, isEnabled: !wizard.isScanningAgain && !wizard.isSaving
                    ) {
                        Task { await wizard.scanAgain() }
                    }
                    secondary(finishTitle, isEnabled: !wizard.isScanningAgain && !wizard.isSaving) { finish() }
                } else {
                    primary(finishTitle, isBusy: wizard.isSaving, isEnabled: !wizard.isSaving) { finish() }
                }
            }
        }
        .padding(.horizontal, 20)
        .padding(.top, 12)
        .padding(.bottom, 8)
        .frame(maxWidth: .infinity)
        .background(.regularMaterial)
        .overlay(alignment: .top) {
            Divider()
        }
    }

    private var finishTitle: String {
        let count = wizard.checkedCount
        // Nothing is added to a Host that is in the catalog: its Servers turn on.
        guard wizard.existing == nil else {
            guard count > 0 else { return String(localized: "Done") }
            return String(
                localized: "Turn On \(count) Servers",
                comment: "Button on Add Host's last step for a Host that is already added. Argument: how many servers are checked.")
        }
        guard count > 0 else { return String(localized: "Add Host Without Servers") }
        return String(
            localized: "Add Host with \(count) Servers",
            comment: "Button on Add Host's last step. Argument: how many servers are checked.")
    }

    private func primary(
        _ title: String, isBusy: Bool = false, isEnabled: Bool = true, action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            HStack(spacing: 8) {
                if isBusy { ProgressView() }
                Text(title)
            }
            .frame(maxWidth: .infinity)
        }
        .modifier(GlassButtonStyleModifier(prominence: .primary))
        .buttonBorderShape(.capsule)
        .controlSize(.large)
        .disabled(!isEnabled)
        .accessibilityIdentifier("hosts.wizard.primary")
    }

    private func secondary(_ title: String, isEnabled: Bool = true, action: @escaping () -> Void) -> some View {
        Button(title, action: action)
            .frame(maxWidth: .infinity, minHeight: 44)
            .disabled(!isEnabled)
            .accessibilityIdentifier("hosts.wizard.secondary")
    }

    private var devicePublicKeyLine: String? {
        try? dependencies.credentials.deviceKey().authorizedKeysLine(comment: "heeler")
    }

    private func dismissKeyboard() {
        focusedField = nil
        isPasswordFocused = false
        UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
    }

    private func connect() {
        dismissKeyboard()
        didCopyCommand = false
        didCopyDeviceKey = false
        isFailureDetailExpanded = false
        Task { await wizard.connect() }
    }

    private func finish() {
        Task {
            let switcher = HostServerSwitch(catalog: catalog, dependencies: dependencies)
            guard let member = await wizard.finish(switcher: switcher, discoveries: discoveries) else { return }
            if wizard.saveFailure == nil {
                close(pointingAt: member)
            } else {
                savedMember = member
            }
        }
    }

    private func close(pointingAt member: Host.ID) {
        dismiss()
        onAdded(member)
    }
}

/// Where the wizard is among its three steps.
private struct NewHostWizardSteps: View {
    let current: NewHostWizard.Step

    var body: some View {
        HStack(spacing: 8) {
            ForEach(NewHostWizard.Step.allCases, id: \.self) { @Sendable [current] step in
                VStack(alignment: .leading, spacing: 4) {
                    Capsule()
                        .fill(step.rawValue <= current.rawValue ? AnyShapeStyle(.tint) : AnyShapeStyle(.quaternary))
                        .frame(height: 4)
                    Text(step.title)
                        .font(.caption.weight(step == current ? .semibold : .regular))
                        .foregroundStyle(step == current ? .primary : .secondary)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .padding(.horizontal, 4)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(
            String(localized: "Step \(current.rawValue + 1) of \(NewHostWizard.Step.allCases.count), \(current.title)"))
    }
}

extension NewHostWizard.Step {
    var title: String {
        switch self {
        case .connect: String(localized: "Connect")
        case .trust: String(localized: "Trust")
        case .servers: String(localized: "Servers")
        }
    }
}

struct HostFailureCopy {
    let brief: String
    let detail: String?

    static func isAuthenticationFailure(_ failure: HostServerScanner.Failure) -> Bool {
        failure.summary == TransportError.authenticationFailed.presentation.summary
    }

    static func make(
        for failure: HostServerScanner.Failure,
        authMethod: Host.AuthMethod,
        usesCertificate: Bool,
        isWizard: Bool
    ) -> HostFailureCopy {
        if isAuthenticationFailure(failure) {
            switch authMethod {
            case .deviceKey where !usesCertificate:
                let detail = isWizard
                    ? String(
                        localized: "Add this device's key to ~/.ssh/authorized_keys on the Host (or C:\\ProgramData\\ssh\\administrators_authorized_keys for an Administrator account on Windows), or switch to Password, then tap Try Again.")
                    : splitMessage(failure.message).detail
                return HostFailureCopy(
                    brief: String(localized: "This Host rejected your Device Key."),
                    detail: detail)
            case .password:
                let detail = isWizard
                    ? String(localized: "Check the username and password, then tap Try Again.")
                    : splitMessage(failure.message).detail
                return HostFailureCopy(
                    brief: String(localized: "The Host rejected the username or password."),
                    detail: detail)
            default:
                break
            }
        }
        return splitMessage(failure.message)
    }

    static func splitMessage(_ message: String) -> HostFailureCopy {
        let trimmed = message.trimmingCharacters(in: .whitespacesAndNewlines)
        if let range = trimmed.range(of: ". ") {
            let first = String(trimmed[..<range.upperBound]).trimmingCharacters(in: .whitespaces)
            let rest = String(trimmed[range.upperBound...]).trimmingCharacters(in: .whitespacesAndNewlines)
            if !rest.isEmpty {
                return HostFailureCopy(brief: first, detail: rest)
            }
        }
        if let range = trimmed.range(of: "。") {
            let first = String(trimmed[..<range.upperBound]).trimmingCharacters(in: .whitespaces)
            let rest = String(trimmed[range.upperBound...]).trimmingCharacters(in: .whitespacesAndNewlines)
            if !rest.isEmpty {
                return HostFailureCopy(brief: first, detail: rest)
            }
        }
        if let newline = trimmed.firstIndex(of: "\n") {
            let first = String(trimmed[..<newline]).trimmingCharacters(in: .whitespaces)
            let rest = String(trimmed[trimmed.index(after: newline)...]).trimmingCharacters(in: .whitespacesAndNewlines)
            if !first.isEmpty, !rest.isEmpty {
                return HostFailureCopy(brief: first, detail: rest)
            }
        }
        return HostFailureCopy(brief: trimmed, detail: nil)
    }
}

private struct KeyboardDismissTapInstaller: UIViewRepresentable {
    let isEnabled: Bool
    let onDismiss: @MainActor () -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(isEnabled: isEnabled, onDismiss: onDismiss)
    }

    func makeUIView(context: Context) -> ProbeView {
        let view = ProbeView()
        view.isUserInteractionEnabled = false
        let coordinator = context.coordinator
        view.onAttach = { [weak coordinator] probe in
            coordinator?.attachIfNeeded(from: probe)
        }
        return view
    }

    func updateUIView(_ uiView: ProbeView, context: Context) {
        context.coordinator.isEnabled = isEnabled
        context.coordinator.onDismiss = onDismiss
        context.coordinator.attachIfNeeded(from: uiView)
    }

    static func dismantleUIView(_ uiView: ProbeView, coordinator: Coordinator) {
        coordinator.detach()
    }

    final class ProbeView: UIView {
        var onAttach: ((UIView) -> Void)?

        override func didMoveToWindow() {
            super.didMoveToWindow()
            onAttach?(self)
        }

        override func layoutSubviews() {
            super.layoutSubviews()
            onAttach?(self)
        }
    }

    @MainActor
    final class Coordinator: NSObject, UIGestureRecognizerDelegate {
        var isEnabled: Bool {
            didSet {
                recognizer?.isEnabled = isEnabled
            }
        }
        var onDismiss: @MainActor () -> Void
        private weak var attachedView: UIView?
        private var recognizer: UITapGestureRecognizer?

        init(isEnabled: Bool, onDismiss: @escaping @MainActor () -> Void) {
            self.isEnabled = isEnabled
            self.onDismiss = onDismiss
        }

        func attachIfNeeded(from probe: UIView) {
            guard let targetView = findContainerView(from: probe) else { return }
            if attachedView === targetView, recognizer != nil {
                recognizer?.isEnabled = isEnabled
                return
            }
            detach()
            let tap = UITapGestureRecognizer(target: self, action: #selector(handleTap))
            tap.delegate = self
            tap.cancelsTouchesInView = false
            tap.delaysTouchesBegan = false
            tap.delaysTouchesEnded = false
            tap.isEnabled = isEnabled
            targetView.addGestureRecognizer(tap)
            attachedView = targetView
            recognizer = tap
        }

        func detach() {
            if let attachedView, let recognizer {
                attachedView.removeGestureRecognizer(recognizer)
            }
            attachedView = nil
            recognizer = nil
        }

        private func findContainerView(from probe: UIView) -> UIView? {
            var responder: UIResponder? = probe
            while let current = responder, !(current is UIViewController) {
                responder = current.next
            }
            return (responder as? UIViewController)?.view
        }

        @objc private func handleTap() {
            onDismiss()
        }

        func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
            guard isEnabled else { return false }
            var current: UIView? = touch.view
            while let view = current {
                if view is UITextField || view is UITextView || view is UITextInput || view is UINavigationBar {
                    return false
                }
                if view === attachedView {
                    break
                }
                current = view.superview
            }
            return true
        }

        func gestureRecognizer(
            _ gestureRecognizer: UIGestureRecognizer,
            shouldRecognizeSimultaneouslyWith otherGestureRecognizer: UIGestureRecognizer
        ) -> Bool {
            true
        }
    }
}
