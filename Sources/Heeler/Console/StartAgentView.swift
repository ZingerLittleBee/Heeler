import SwiftUI
import HeelerCore
import HeelerDomain
import UIKit

/// The new-agent sheet (#12, User Story 8): pick a Host and a launch target
/// (an existing Workspace or a new one at a remote directory), type an
/// installed Agent and its native arguments, and dispatch it through the
/// Transport launch flow. On success the sheet dismisses and hands the
/// started Agent's identity to `onStarted`; the owner opens it, so a fresh
/// launch lands in its terminal instead of back on the list.
struct StartAgentView: View {
    /// The form's store, made once per presentation. A sheet's parent builds
    /// this view again on every pass of its `body`; a store made in `init`
    /// would be made each time, only for `@State` to keep the first.
    @State private var storage: LazyStore
    @State private var showsServerDetails = false
    private let onStarted: (ConsoleAgent.ID) -> Void
    private let console: ConsoleStore
    private let hosts: [Host]
    @Environment(\.dismiss) private var dismiss

    init(
        store: StartAgentStore, console: ConsoleStore,
        onStarted: @escaping (ConsoleAgent.ID) -> Void = { _ in }
    ) {
        self.init(hosts: store.hosts, console: console, onStarted: onStarted) { store }
    }

    private init(
        hosts: [Host], console: ConsoleStore, onStarted: @escaping (ConsoleAgent.ID) -> Void,
        makeStore: @escaping () -> StartAgentStore
    ) {
        self.hosts = hosts
        self.onStarted = onStarted
        self.console = console
        _storage = State(initialValue: LazyStore(make: makeStore))
    }

    init(
        hosts: [Host], console: ConsoleStore,
        origin: StartAgentStore.LaunchOrigin? = nil,
        gitHubLaunch: StartAgentStore.GitHubLaunch? = nil,
        onStarted: @escaping (ConsoleAgent.ID) -> Void
    ) {
        self.init(hosts: hosts, console: console, onStarted: onStarted) {
            StartAgentStore(
                hosts: hosts,
                workspaces: { console.workspaces(for: $0) },
                existingAgentNames: { console.takenAgentNames(on: $0) },
                discoverAgentKinds: { try await console.availableAgentKinds(on: $0) },
                discoverTemplates: { try await console.availableTemplates(on: $0) },
                knownAgents: { console.detectedAgents(on: $0) },
                startTemplate: { try await console.startTemplate($0, on: $1) },
                remoteHome: { try await console.remoteHomeDirectory(on: $0) },
                start: { params, destination, hostID in
                    switch destination {
                    case .existingWorkspace:
                        try await console.startAgent(params, on: hostID)
                    case .newWorktree(let worktree):
                        try await console.startAgentInNewWorktree(
                            params, worktree: worktree, on: hostID)
                    case .newWorkspace(let workspace):
                        try await console.startAgentInNewWorkspace(
                            params, workspace: workspace, on: hostID)
                    }
                },
                awaitAgentVisible: { await console.waitForAgent($0) },
                isAgentListed: { id in console.agents.contains { $0.id == id } },
                programExit: { console.programExit(of: $0) },
                recordLaunchPreset: { console.recordLaunchPreset($0, for: $1) },
                origin: origin,
                gitHubLaunch: gitHubLaunch,
                offersDesktopAppNames: { console.capabilities(for: $0).namesNewWorkspaces },
                offersConnectedWorktrees: { console.capabilities(for: $0).createsWorktrees },
                capabilities: { console.capabilities(for: $0) },
                serverAvailability: { console.launchAvailability(of: $0) },
                redialServer: { await console.redialForLaunch($0) },
                presets: { console.launchPresets.presets },
                accountVariable: { hostID, kind in try await console.accountVariable(for: kind, on: hostID) },
                stagePrompt: { try await console.stagePrompt($0, on: $1) })
        }
    }

    private var store: StartAgentStore { storage.store }

    var body: some View {
        @Bindable var store = self.store
        NavigationStack {
            Form {
                if let origin = store.origin {
                    Section {
                        Text(origin.cwd)
                            .font(.footnote.monospaced())
                            .lineLimit(1)
                            .truncationMode(.middle)
                    } header: {
                        Text("Directory")
                    } footer: {
                        Text(store.offersWorkspaceAndTabNames
                            ? String(localized: "The Agent starts in a new tab here, next to the one you opened this from.")
                            : String(localized: "The Agent starts in this directory."))
                    }
                } else {
                    Section("Host") {
                        StartHostPickers(
                            hosts: store.hostChoices,
                            selectedHost: $store.selectedHostConnection,
                            servers: store.serversForSelectedHost,
                            offersServerChoice: store.offersServerChoice,
                            selectedServerID: $store.selectedHostID,
                            serverAvailabilities: store.serverAvailabilities,
                            isCheckingServers: store.isCheckingServers,
                            onOpenServerMenu: { store.beginRecheckUnavailableServers() != nil },
                            onCheckAgain: store.offersServerRecheck
                                ? { _ = store.beginRecheckUnavailableServers() } : nil)
                        if store.serversForSelectedHost.count == 1, let server = store.serversForSelectedHost.first,
                           server.serverKind == .rex {
                            LabeledContent("Server", value: LaunchHostChoice.serverLabel(for: server))
                        }
                    }
                }

                if let notice = store.selectedServerNotice {
                    serverUnavailableSection(notice)
                } else {
                    if store.origin == nil {
                        Section {
                            StartWorkspacePicker(
                                workspaces: store.workspaces,
                                selectedWorkspaceID: store.launchTarget == .existingWorkspace
                                    ? store.selectedWorkspaceID : nil,
                                directories: store.directories,
                                newDirectory: store.newWorkspaceDirectory.isEmpty
                                    ? nil : store.newWorkspaceDirectory,
                                isNewWorkspaceSelected: store.launchTarget == .newWorkspace,
                                canBrowse: store.selectedHostID != nil,
                                onSelect: store.selectExistingWorkspace,
                                onSelectDirectory: store.selectDirectory,
                                onSelectNewWorkspace: store.selectNewWorkspace,
                                makeBrowser: makeDirectoryBrowser,
                                home: knownHome)
                            if store.launchTarget == .newWorkspace {
                                if store.offersWorkspaceName && !store.startsInNewWorktree {
                                    TextField(
                                        String(localized: "Workspace name (optional)"),
                                        text: $store.newWorkspaceLabel)
                                        .autocorrectionDisabled()
                                }
                                if store.newWorkspaceDirectory.isEmpty {
                                    Label(
                                        "Directory: the Host's home directory",
                                        systemImage: "house")
                                        .font(.callout)
                                        .foregroundStyle(.secondary)
                                }
                            }
                        } header: {
                            Text("Workspace")
                        } footer: {
                            if store.launchTarget == .newWorkspace && store.startsInNewWorktree {
                                Text("Creates a fresh Workspace in the new worktree, named after its branch.")
                            } else if store.launchTarget == .newWorkspace {
                                Text(store.offersWorkspaceName
                                    ? String(localized: "Creates a fresh Workspace on the Host. An empty name uses the directory's name.")
                                    : String(localized: "Creates a Workspace in this directory, named after its folder."))
                            } else if let note = store.gitHubWorkspaceNote {
                                Text(note)
                            }
                        }
                    }

                    if store.offersWorktree {
                        Section {
                            Toggle("Start in a new worktree", isOn: $store.startsInNewWorktree)
                                .disabled(!store.canStartInNewWorktree)
                            if store.startsInNewWorktree {
                                let branchTitle: LocalizedStringKey =
                                    store.followsGitHubItem ? "Branch" : "Branch (optional)"
                                HStack(spacing: 0) {
                                    WorktreeRefField(title: branchTitle, text: $store.worktreeBranch)
                                        .accessibilityIdentifier("startAgent.worktreeBranch")
                                    if !store.worktreeBranch.isEmpty {
                                        Button {
                                            store.worktreeBranch = ""
                                        } label: {
                                            Image(systemName: "xmark.circle.fill")
                                                .symbolRenderingMode(.monochrome)
                                                .foregroundStyle(Color(uiColor: .systemGray))
                                                .frame(width: 44, height: 44)
                                                .contentShape(Rectangle())
                                        }
                                        .buttonStyle(.borderless)
                                        .tint(Color(uiColor: .systemGray))
                                        .accessibilityLabel(
                                            Text(
                                                "Clear text",
                                                comment: "Accessibility label for the button that clears the rename text field."
                                            ))
                                    }
                                    Button {
                                        store.regenerateWorktreeBranch()
                                    } label: {
                                        Image(systemName: "arrow.clockwise")
                                            .foregroundStyle(.secondary)
                                            .frame(width: 44, height: 44)
                                            .contentShape(Rectangle())
                                    }
                                    .buttonStyle(.borderless)
                                    .tint(.secondary)
                                    .accessibilityLabel(
                                        Text(
                                            "Generate random branch",
                                            comment: "Accessibility label for the button that generates a random worktree branch name."
                                        ))
                                    .accessibilityIdentifier("startAgent.regenerateBranch")
                                }
                                // Following an item, the item decides the base.
                                if !store.followsGitHubItem {
                                    WorktreeRefField(title: "Base (optional)", text: $store.worktreeBase)
                                }
                                if let message = store.worktreeBranchErrorMessage {
                                    errorRow(message, .branch)
                                }
                            }
                        } header: {
                            Text("Worktree")
                        } footer: {
                            if let note = store.gitHubWorktreeNote {
                                Text(note)
                            } else if store.launchTarget == .newWorkspace {
                                if !store.canStartInNewWorktree {
                                    Text("Browse to a directory in a git repository to start in a new worktree of it.")
                                } else if store.startsInNewWorktree {
                                    Text(
                                        "A fresh checkout of the directory's repository. Empty fields use a generated worktree/ branch off HEAD."
                                    )
                                } else {
                                    Text("Run the agent in a clean checkout of the directory's repository instead of the directory itself.")
                                }
                            } else if store.startsInNewWorktree {
                                Text(
                                    "A fresh checkout of the workspace's repository. Empty fields use a generated worktree/ branch off HEAD."
                                )
                            } else {
                                Text(
                                    "Run the agent in a clean checkout instead of the workspace itself."
                                )
                            }
                        }
                    }

                    Section {
                        if let message = store.launchUnavailableMessage {
                            Text(message).foregroundStyle(.secondary)
                        } else {
                            switch store.agentDiscoveryState {
                            case _ where store.isStartingTemplate:
                                HStack {
                                    ProgressView()
                                    if let name = store.selectedTemplate?.name {
                                        Text("Starting \(name)…")
                                    } else {
                                        Text("Starting the Template…")
                                    }
                                }
                            case .idle:
                                Text("Select a Host to detect installed Agents.")
                                    .foregroundStyle(.secondary)
                            case .loading:
                                HStack {
                                    ProgressView()
                                    Text("Detecting installed Agents…")
                                }
                            case .loaded where store.availableAgentKinds.isEmpty && store.availableTemplates.isEmpty:
                                ContentUnavailableView(
                                    "No Agents Found",
                                    systemImage: "magnifyingglass",
                                    description: Text(
                                        "Install a supported Agent CLI on this Host, then try again."))
                            case .loaded:
                                agentPicker
                                if !store.selectedAgentPresets.isEmpty {
                                    Picker("Preset", selection: $store.selectedPresetID) {
                                        Text("None").tag(LaunchPreset.ID?.none)
                                        ForEach(store.selectedAgentPresets) { @Sendable preset in
                                            AgentKindMenuLabel(preset.name, kind: preset.kind)
                                                .tag(LaunchPreset.ID?.some(preset.id))
                                        }
                                    }
                                    .accessibilityIdentifier("startAgent.preset")
                                    if let preset = store.selectedPreset {
                                        LaunchPresetSummary(preset: preset)
                                    }
                                }
                            case .failed(let message):
                                Label(message, systemImage: "exclamationmark.triangle")
                                    .foregroundStyle(.errorInk)
                                if !store.availableTemplates.isEmpty {
                                    agentPicker
                                }
                            }
                        }
                    } header: {
                        HStack {
                            Text("Agent")
                            Spacer()
                            if offersDetectAgain {
                                Button("Detect Again") { Task { await store.detectAgentsAgain() } }
                                    .textCase(nil)
                                    .disabled(isDetecting)
                            }
                        }
                    } footer: {
                        if let template = store.selectedTemplate {
                            VStack(alignment: .leading) {
                                if !template.description.isEmpty {
                                    Text(template.description)
                                }
                                Text("Its first start can take up to 35 seconds.")
                                if let note = store.gitHubAgentNote {
                                    Text(note)
                                }
                            }
                        } else if let note = store.gitHubAgentNote {
                            Text(note)
                        } else {
                            Text(store.discoversThroughUserShell
                                ? String(localized: "Agents your own shell on this Host can run. Launch Presets live in Settings › Agents & Accounts.")
                                : String(localized: "Agents installed and launchable from this Host's PATH. Launch Presets live in Settings › Agents & Accounts."))
                        }
                    }

                    if store.offersPrompt {
                        Section {
                            TextField(
                                String(localized: "Prompt (optional)"),
                                text: $store.prompt, axis: .vertical)
                                .lineLimit(1...8)
                                .accessibilityIdentifier("startAgent.prompt")
                        } header: {
                            Text("Prompt")
                        } footer: {
                            if let message = store.promptErrorMessage {
                                Text(message).foregroundStyle(.red)
                            } else {
                                Text("Sent to the Agent as its first prompt. Line breaks become spaces. A long prompt is saved as a file on the Host for the Agent to read.")
                            }
                        }
                    }

                    Section {
                        TextField("Agent name (optional)", text: $store.name)
                            .autocorrectionDisabled()
                            .textInputAutocapitalization(.never)
                        if let message = store.nameErrorMessage {
                            errorRow(message, .name)
                        }
                    } header: {
                        Text("Agent Name")
                    } footer: {
                        if let defaultName = store.defaultAgentName {
                            Text("Empty names the agent \(Text(defaultName).monospaced()).")
                        } else {
                            Text("Empty names the agent after its kind.")
                        }
                    }

                    if store.offersWorkspaceAndTabNames {
                        Section {
                            TextField("Tab name (optional)", text: $store.tabLabel)
                                .autocorrectionDisabled()
                        } header: {
                            Text("Tab Name")
                        } footer: {
                            Text("Empty lets Herdr or a title plugin name the tab.")
                        }
                    }

                    if store.offersArguments {
                        Section {
                            AgentArgumentsField(
                                text: $store.arguments,
                                placeholder: String(localized: "Arguments (optional)"))
                            if let message = store.argumentErrorMessage {
                                errorRow(message, .arguments)
                            }
                        } header: {
                            Text("Arguments")
                        } footer: {
                            Text(
                                "Quotes and backslash escapes are supported.\ne.g. \(Text(#"--model "gpt 5" --continue"#).monospaced())"
                            )
                        }
                    }
                }

                if let message = startFailure {
                    Section {
                        errorRow(message, .start)
                    }
                }
            }
            // The last footer ends clear of the sheet's rounded corners
            // when the form fits it.
            .contentMargins(.bottom, 20, for: .scrollContent)
            .modifier(RevealsFormErrors(errors: [
                .branch: store.worktreeBranchErrorMessage,
                .name: store.nameErrorMessage,
                .arguments: store.offersArguments ? store.argumentErrorMessage : nil,
                .start: startFailure,
            ]))
            // The form grows as a Host adds its Agent and argument rows; a
            // fixed form cut them off under a scroll.
            .consoleSheetPage()
            .task(id: store.selectedHostID) {
                if let hostID = store.selectedHostID { await console.checkNewAgentOffers(on: hostID) }
            }
            .navigationTitle("New Agent")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                        .disabled(!store.canDismiss)
                }
                ToolbarItem(placement: .confirmationAction) {
                    if store.state == .starting {
                        ProgressView()
                    } else {
                        Button("Start") {
                            Task { await store.submit() }
                        }
                        .disabled(!store.canSubmit)
                    }
                }
            }
            .onChange(of: store.state) {
                if case .started(let id) = store.state {
                    dismiss()
                    onStarted(id)
                } else if store.state == .startedAsTerminal {
                    dismiss()
                }
            }
            .onChange(of: hosts) { store.updateHosts(hosts) }
            .task(id: store.discoveryHostID) {
                await store.discoverAgents()
            }
            .onChange(of: store.selectedServerAvailability.isReady) {
                Task { await store.rediscoverAgentsAfterReconnect() }
            }
            .task(id: store.selectedHostConnection) {
                await store.recheckSelectedServerIfUnavailable()
            }
            .interactiveDismissDisabled(!store.canDismiss)
        }
    }

    /// An error line, as a row of the field's own section: a section's
    /// footer is no place a scroll can be sent to, and under a field the
    /// keyboard covers it.
    private func errorRow(_ message: String, _ error: FormError) -> some View {
        Label(message, systemImage: "exclamationmark.triangle")
            .foregroundStyle(.errorInk)
            .id(error)
    }

    private var offersDetectAgain: Bool {
        guard store.launchUnavailableMessage == nil else { return false }
        if case .idle = store.agentDiscoveryState { return false }
        return true
    }

    private var isDetecting: Bool {
        if case .loading = store.agentDiscoveryState { return true }
        return store.isRefreshingAgents || store.isStartingTemplate
    }

    private func serverUnavailableSection(_ notice: LaunchServerNotice) -> some View {
        Section {
            ContentUnavailableView {
                Label(notice.title, systemImage: "server.rack")
            } description: {
                if let suggestion = notice.suggestion {
                    Text(suggestion)
                }
            } actions: {
                if notice.isChecking || notice.offersRetry {
                    Button {
                        Task { await store.retryServer(notice.id) }
                    } label: {
                        Text("Check Again")
                            .opacity(notice.isChecking ? 0 : 1)
                            .overlay {
                                if notice.isChecking {
                                    ProgressView()
                                }
                            }
                    }
                    .disabled(notice.isChecking)
                    .accessibilityLabel(notice.isChecking ? Text("Checking…") : Text("Check Again"))
                }
            }
            .alignmentGuide(.listRowSeparatorLeading) { _ in 0 }
            if let detail = notice.detail {
                Button("Details") { showsServerDetails = true }
                    .sheet(isPresented: $showsServerDetails) {
                        ServerDetailsSheet(message: detail)
                    }
            }
        }
    }

    /// Why Start failed, shown at the form's end.
    private var startFailure: String? {
        if case .failed(let message) = store.state { message } else { nil }
    }

    private var agentPicker: some View {
        @Bindable var store = self.store
        return Picker("Agent", selection: $store.selectedAgent) {
            ForEach(store.availableAgentKinds) { @Sendable kind in
                AgentKindMenuLabel(kind.displayName, kind: kind)
                    .tag(StartAgentStore.AgentChoice?.some(.kind(kind)))
            }
            if !store.availablePresets.isEmpty {
                Section("Launch Presets") {
                    ForEach(store.availablePresets) { @Sendable preset in
                        AgentKindMenuLabel(
                            "\(preset.name) · \(preset.kind.displayName)", kind: preset.kind)
                            .tag(StartAgentStore.AgentChoice?.some(.preset(preset.id)))
                    }
                }
            }
            if !store.availableTemplates.isEmpty {
                Section("Templates") {
                    ForEach(store.availableTemplates) { @Sendable template in
                        Text(template.name)
                            .tag(StartAgentStore.AgentChoice?.some(.template(template)))
                    }
                }
            }
        }
        .accessibilityIdentifier("startAgent.agent")
    }

    private var knownHome: String? {
        store.selectedHostID.flatMap { console.knownHomeDirectory(on: $0) }
    }

    private func makeDirectoryBrowser() -> RemoteDirectoryBrowser? {
        guard let hostID = store.selectedHostID else { return nil }
        return RemoteDirectoryBrowser(
            initialPath: store.initialBrowseDirectory,
            resolveHome: { try await console.remoteHomeDirectory(on: hostID) },
            list: { try await console.listRemoteDirectories(at: $0, on: hostID) },
            makeDirectory: { try await console.makeRemoteDirectory(at: $0, on: hostID) })
    }
}

/// The form's error lines, in the order the form shows them.
private enum FormError: CaseIterable {
    /// Under the Worktree's Branch and Base fields.
    case branch
    /// Under the Agent name field.
    case name
    /// Under the Arguments field.
    case arguments
    /// Why Start failed, at the form's end.
    case start
}

/// Scrolls an error line into view as it appears or changes. A field's sits
/// under it, where the keyboard covers it while the field is typed in, and a
/// failed Start's at the form's end, below the fold, where Start would
/// otherwise seem to have done nothing. It scrolls only as far as the line
/// needs, so one already in view stays where it is.
private struct RevealsFormErrors: ViewModifier {
    let errors: [FormError: String?]
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func body(content: Content) -> some View {
        ScrollViewReader { proxy in
            content.onChange(of: errors) { old, new in
                let shown = FormError.allCases.first { error in
                    guard let message = new[error] ?? nil else { return false }
                    return message != old[error] ?? nil
                }
                guard let shown else { return }
                if reduceMotion {
                    proxy.scrollTo(shown)
                } else {
                    withAnimation { proxy.scrollTo(shown) }
                }
            }
        }
    }
}

/// A Worktree's branch or base: a git ref, typed as it is. At accessibility
/// sizes it wraps, as the form's other rows put their values on lines of
/// their own there; one line showed a few characters of a long branch name.
/// Return still ends the field there instead of starting a line.
private struct WorktreeRefField: View {
    let title: LocalizedStringKey
    @Binding var text: String
    @FocusState private var isFocused: Bool
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var body: some View {
        TextField(
            title,
            text: Binding(
                get: { text },
                set: { value in
                    guard value.contains(where: \.isNewline) else {
                        text = value
                        return
                    }
                    text = value.filter { !$0.isNewline }
                    isFocused = false
                }),
            axis: dynamicTypeSize.isAccessibilitySize ? .vertical : .horizontal)
            .focused($isFocused)
            .font(.callout.monospaced())
            .autocorrectionDisabled()
            .textInputAutocapitalization(.never)
            // A placeholder is no label: once filled, VoiceOver read only
            // the value.
            .accessibilityLabel(Text(title))
    }
}

/// Picks a Host by its name alone, and adds a Server picker only when that
/// Host offers more than one Server here.
struct StartHostPickers: View {
    let hosts: [LaunchHostChoice]
    @Binding var selectedHost: HostMachine.Connection?
    let servers: [Host]
    let offersServerChoice: Bool
    @Binding var selectedServerID: Host.ID?
    var serverAvailabilities: [Host.ID: LaunchServerAvailability] = [:]
    var isCheckingServers = false
    var onOpenServerMenu: (() -> Bool)? = nil
    var onCheckAgain: (() -> Void)? = nil

    var body: some View {
        Picker("Host", selection: $selectedHost) {
            if selectedHost == nil {
                Text("Select a Host").tag(HostMachine.Connection?.none)
            }
            ForEach(hosts) { @Sendable host in
                Text(host.name).tag(HostMachine.Connection?.some(host.id))
            }
        }
        if offersServerChoice {
            StartServerPicker(
                servers: servers, selectedServerID: $selectedServerID, serverAvailabilities: serverAvailabilities,
                isCheckingServers: isCheckingServers, onOpenMenu: onOpenServerMenu, onCheckAgain: onCheckAgain)
        }
    }
}

struct StartServerPicker: View {
    let servers: [Host]
    @Binding var selectedServerID: Host.ID?
    var serverAvailabilities: [Host.ID: LaunchServerAvailability] = [:]
    var isCheckingServers = false
    var onOpenMenu: (() -> Bool)? = nil
    var onCheckAgain: (() -> Void)? = nil
    var tintsValue = false

    private var selectedServerLabel: String {
        servers.first { $0.id == selectedServerID }.map(LaunchHostChoice.serverLabel(for:)) ?? ""
    }

    private var serverMenuItems: [ServerMenuItem] {
        servers.map { server in
            let availability = serverAvailabilities[server.id]
            return ServerMenuItem(
                id: server.id,
                label: LaunchHostChoice.serverLabel(for: server),
                isSelected: server.id == selectedServerID,
                isReady: availability?.isReady ?? true,
                state: availability?.state)
        }
    }

    var body: some View {
        LabeledContent {
            ServerMenuButton(
                selectedLabel: selectedServerLabel,
                items: serverMenuItems,
                offersRecheck: onCheckAgain != nil,
                isCheckingServers: isCheckingServers,
                tintsValue: tintsValue,
                onSelect: { selectedServerID = $0 },
                onOpenMenu: onOpenMenu,
                onCheckAgain: onCheckAgain)
        } label: {
            HStack {
                Text("Server")
                ProgressView()
                    .opacity(isCheckingServers ? 1 : 0)
                    .accessibilityHidden(!isCheckingServers)
            }
        }
    }
}

private struct ServerMenuItem: Equatable {
    let id: Host.ID
    let label: String
    let isSelected: Bool
    let isReady: Bool
    let state: String?
}

private struct ServerMenuButton: UIViewRepresentable {
    struct MenuSnapshot: Equatable {
        let items: [ServerMenuItem]
        let offersRecheck: Bool
        let isCheckingServers: Bool
    }

    let selectedLabel: String
    let items: [ServerMenuItem]
    let offersRecheck: Bool
    let isCheckingServers: Bool
    let tintsValue: Bool
    let onSelect: (Host.ID) -> Void
    let onOpenMenu: (() -> Bool)?
    let onCheckAgain: (() -> Void)?

    func makeCoordinator() -> Coordinator {
        Coordinator(
            onSelect: onSelect,
            onOpenMenu: onOpenMenu,
            onCheckAgain: onCheckAgain)
    }

    func makeUIView(context: Context) -> UIButton {
        let coordinator = context.coordinator
        let button = UIButton(type: .system)
        button.showsMenuAsPrimaryAction = true
        button.changesSelectionAsPrimaryAction = false
        button.setContentHuggingPriority(.required, for: .vertical)
        button.setContentHuggingPriority(.required, for: .horizontal)
        button.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        button.addAction(
            UIAction { [weak button] _ in
                guard let button, coordinator.onOpenMenu?() == true else { return }
                coordinator.applyCheckingMenu(to: button)
            },
            for: .menuActionTriggered)
        return button
    }

    func updateUIView(_ button: UIButton, context: Context) {
        let coordinator = context.coordinator
        coordinator.onSelect = onSelect
        coordinator.onOpenMenu = onOpenMenu
        coordinator.onCheckAgain = onCheckAgain

        if coordinator.lastSelectedLabel != selectedLabel
            || coordinator.lastDynamicTypeSize != context.environment.dynamicTypeSize
            || coordinator.lastTintsValue != tintsValue
        {
            coordinator.lastSelectedLabel = selectedLabel
            coordinator.lastDynamicTypeSize = context.environment.dynamicTypeSize
            coordinator.lastTintsValue = tintsValue
            var configuration = UIButton.Configuration.plain()
            configuration.title = selectedLabel
            configuration.titleLineBreakMode = .byTruncatingTail
            configuration.image = UIImage(
                systemName: "chevron.up.chevron.down",
                withConfiguration: UIImage.SymbolConfiguration(textStyle: .footnote, scale: .small)
                    .applying(UIImage.SymbolConfiguration(weight: .medium)))
            configuration.imagePlacement = .trailing
            configuration.imagePadding = 4
            configuration.baseForegroundColor = tintsValue ? nil : .secondaryLabel
            configuration.contentInsets = .zero
            configuration.titleTextAttributesTransformer = UIConfigurationTextAttributesTransformer { incoming in
                var attributes = incoming
                attributes.font = UIFont.preferredFont(forTextStyle: .body)
                return attributes
            }
            button.configuration = configuration
            button.accessibilityLabel = String(localized: "Server")
            button.accessibilityValue = selectedLabel
        }
        button.isEnabled = context.environment.isEnabled

        let snapshot = MenuSnapshot(
            items: items,
            offersRecheck: offersRecheck,
            isCheckingServers: isCheckingServers)
        if coordinator.lastSnapshot != snapshot {
            coordinator.apply(snapshot, to: button)
        }
    }

    func sizeThatFits(_ proposal: ProposedViewSize, uiView: UIButton, context: Context) -> CGSize? {
        let fitting = uiView.systemLayoutSizeFitting(UIView.layoutFittingCompressedSize)
        if let maxWidth = proposal.width, maxWidth.isFinite, fitting.width > maxWidth {
            return CGSize(width: maxWidth, height: fitting.height)
        }
        return fitting
    }

    @MainActor
    final class Coordinator {
        var onSelect: (Host.ID) -> Void
        var onOpenMenu: (() -> Bool)?
        var onCheckAgain: (() -> Void)?
        var lastSelectedLabel: String?
        var lastDynamicTypeSize: DynamicTypeSize?
        var lastTintsValue: Bool?
        var lastSnapshot: MenuSnapshot?

        init(
            onSelect: @escaping (Host.ID) -> Void,
            onOpenMenu: (() -> Bool)?,
            onCheckAgain: (() -> Void)?
        ) {
            self.onSelect = onSelect
            self.onOpenMenu = onOpenMenu
            self.onCheckAgain = onCheckAgain
        }

        func apply(_ snapshot: MenuSnapshot, to button: UIButton) {
            lastSnapshot = snapshot
            let menu = makeMenu(for: snapshot, button: button)
            button.menu = menu
            button.contextMenuInteraction?.updateVisibleMenu { _ in menu }
        }

        func applyCheckingMenu(to button: UIButton) {
            guard let current = lastSnapshot, current.offersRecheck, !current.isCheckingServers else { return }
            let next = MenuSnapshot(
                items: current.items,
                offersRecheck: true,
                isCheckingServers: true)
            apply(next, to: button)
        }

        private func makeMenu(for snapshot: MenuSnapshot, button: UIButton) -> UIMenu {
            let serverActions: [UIMenuElement] = snapshot.items.map { item in
                let identifier = UIAction.Identifier("startAgent.server.\(item.id.uuidString)")
                if !item.isReady {
                    return UIAction(
                        title: item.label,
                        subtitle: item.state,
                        identifier: identifier,
                        attributes: [.disabled],
                        state: item.isSelected ? .on : .off
                    ) { _ in }
                }
                return UIAction(
                    title: item.label,
                    identifier: identifier,
                    state: item.isSelected ? .on : .off
                ) { [weak self] _ in
                    self?.onSelect(item.id)
                }
            }
            var children: [UIMenuElement] = [
                UIMenu(
                    title: "",
                    identifier: UIMenu.Identifier("startAgent.servers"),
                    options: .displayInline,
                    children: serverActions)
            ]
            if snapshot.offersRecheck {
                let title = snapshot.isCheckingServers
                    ? String(localized: "Checking…")
                    : String(localized: "Check Again")
                let attributes: UIMenuElement.Attributes = snapshot.isCheckingServers
                    ? [.disabled, .keepsMenuPresented]
                    : [.keepsMenuPresented]
                children.append(
                    UIAction(
                        title: title,
                        image: UIImage(systemName: "arrow.clockwise"),
                        identifier: UIAction.Identifier("startAgent.server.checkAgain"),
                        attributes: attributes
                    ) { [weak self] _ in
                        self?.onCheckAgain?()
                    })
            }
            return UIMenu(title: "", children: children)
        }
    }
}

struct ServerDetailsSheet: View {
    let message: String

    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Text(message)
                        .textSelection(.enabled)
                }
            }
            .navigationTitle("Details")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
        }
        .presentationDetents([.medium, .large])
    }
}

/// Browsing only updates the launch draft.
struct StartWorkspacePicker: View {
    private enum Selection: Hashable {
        case existing(String)
        case directory(String)
        case home
    }

    let workspaces: [ConsoleWorkspace]
    let selectedWorkspaceID: String?
    let directories: WorkspaceDirectories
    let newDirectory: String?
    let isNewWorkspaceSelected: Bool
    let canBrowse: Bool
    let onSelect: (String) -> Void
    let onSelectDirectory: (String) -> Void
    let onSelectNewWorkspace: () -> Void
    let makeBrowser: () -> RemoteDirectoryBrowser?
    var home: String? = nil
    var tintsValue = false
    var directory: (ConsoleWorkspace) -> String? = { $0.launchDirectory }

    @State private var isPresented = false
    @State private var browser: RemoteDirectoryBrowser?
    @State private var isBrowsing = false

    private var savedDirectories: [String] { directories.saved }

    private var selection: Selection? {
        guard isNewWorkspaceSelected else { return selectedWorkspaceID.map(Selection.existing) }
        return newDirectory.map(Selection.directory) ?? .home
    }

    private var unsavedDirectory: String? {
        guard isNewWorkspaceSelected, let newDirectory, !savedDirectories.contains(newDirectory) else { return nil }
        return newDirectory
    }

    private var value: String {
        if isNewWorkspaceSelected {
            return newDirectory.map(RemoteHostPath.lastComponent(of:)) ?? String(localized: "Home")
        }
        return workspaces.first { $0.id == selectedWorkspaceID }?.label ?? String(localized: "None reported")
    }

    private var selectedDirectory: String? {
        let path =
            isNewWorkspaceSelected
            ? newDirectory : workspaces.first { $0.id == selectedWorkspaceID }.flatMap(directory)
        return path.map { RemoteHostPath.abbreviatingHome($0, home: home) }
    }

    var body: some View {
        Button {
            isBrowsing = false
            isPresented = true
        } label: {
            VStack(alignment: .leading, spacing: 4) {
                HStack(alignment: .firstTextBaseline, spacing: 12) {
                    Text("Workspace")
                        .layoutPriority(1)
                    Spacer(minLength: 8)
                    HStack(alignment: .firstTextBaseline, spacing: 5) {
                        Text(verbatim: value)
                            .lineLimit(1)
                        Image(systemName: "chevron.up.chevron.down")
                            .font(.footnote.weight(.medium))
                            .accessibilityHidden(true)
                    }
                    .foregroundStyle(tintsValue ? AnyShapeStyle(Color.accentColor) : AnyShapeStyle(.secondary))
                }
                if let selectedDirectory {
                    Text(selectedDirectory)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
            }
            .contentShape(Rectangle())
        }
        .tint(.primary)
        .disabled(!canBrowse)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Workspace")
        .accessibilityValue(value)
        .accessibilityAddTraits(.isButton)
        .accessibilityIdentifier("start-workspace-picker")
        .sheet(isPresented: $isPresented) {
            NavigationStack {
                options
                    .navigationTitle("Workspace")
                    .navigationBarTitleDisplayMode(.inline)
                    .toolbar {
                        ToolbarItem(placement: .topBarTrailing) {
                            Button("New Workspace", systemImage: "folder.badge.plus", action: browse)
                                .accessibilityIdentifier("new-workspace")
                        }
                    }
                    .navigationDestination(isPresented: $isBrowsing) {
                        if let browser {
                            RemoteDirectoryBrowserView(
                                browser: browser, directories: directories, home: home, isEmbedded: true
                            ) { path in
                                isPresented = false
                                onSelectDirectory(path)
                            }
                            .id(ObjectIdentifier(browser))
                        }
                    }
            }
            .presentationDetents([.large])
            .presentationDragIndicator(.visible)
        }
    }

    private func browse() {
        guard let made = makeBrowser() else { return }
        browser = made
        isBrowsing = true
    }

    private var options: some View {
        List {
            if !workspaces.isEmpty {
                Section("Workspaces") {
                    ForEach(workspaces) { workspace in
                        option(
                            Text(verbatim: workspace.label),
                            detail: directory(workspace).map { RemoteHostPath.abbreviatingHome($0, home: home) },
                            isSelected: selection == .existing(workspace.id)
                        ) { onSelect(workspace.id) }
                    }
                }
            }
            if !savedDirectories.isEmpty {
                Section("Saved Directories") {
                    ForEach(savedDirectories, id: \.self) { directoryOption($0) }
                }
            }
            if let unsavedDirectory {
                Section {
                    directoryOption(unsavedDirectory)
                }
            } else if isNewWorkspaceSelected && newDirectory == nil {
                Section {
                    option(Text("Home"), detail: nil, isSelected: true, action: onSelectNewWorkspace)
                }
            }
        }
        .buttonStyle(.plain)
        .listStyle(.insetGrouped)
        .listSectionSpacing(.compact)
        .overlay {
            if workspaces.isEmpty && savedDirectories.isEmpty && !isNewWorkspaceSelected {
                ContentUnavailableView {
                    Label("No Workspaces", systemImage: "folder")
                } description: {
                    Text("Choose a directory on this Host to start a new Workspace.")
                } actions: {
                    Button("New Workspace", action: browse)
                        .modifier(SystemGlassButton())
                        .controlSize(.large)
                }
            }
        }
    }

    private func directoryOption(_ directory: String) -> some View {
        option(
            Text(verbatim: RemoteHostPath.lastComponent(of: directory)),
            detail: RemoteHostPath.abbreviatingHome(directory, home: home),
            isSelected: selection == .directory(directory)
        ) { onSelectDirectory(directory) }
    }

    private func option(
        _ title: Text, detail: String?, isSelected: Bool, action: @escaping () -> Void
    ) -> some View {
        Button {
            isPresented = false
            action()
        } label: {
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 2) {
                    title
                        .foregroundStyle(.primary)
                    if let detail {
                        Text(verbatim: detail)
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                            .truncationMode(.middle)
                    }
                }
                Spacer(minLength: 8)
                if isSelected {
                    Image(systemName: "checkmark")
                        .font(.body.weight(.semibold))
                        .foregroundStyle(.tint)
                        .accessibilityHidden(true)
                }
            }
            .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
            .contentShape(Rectangle())
        }
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }
}

private struct SystemGlassButton: ViewModifier {
    func body(content: Content) -> some View {
        if #available(iOS 26.0, *) {
            content.buttonStyle(.glass)
        } else {
            content.buttonStyle(.bordered)
        }
    }
}

/// Makes the form's store the first time the form asks for it.
@MainActor
private final class LazyStore {
    private let make: () -> StartAgentStore
    private(set) lazy var store = make()

    init(make: @escaping () -> StartAgentStore) {
        self.make = make
    }
}
