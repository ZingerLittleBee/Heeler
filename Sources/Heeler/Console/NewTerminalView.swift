import SwiftUI
import HeelerCore
import HeelerDomain

/// The Terminals tab's New Terminal sheet (#316). On success the sheet
/// dismisses and hands the new shell to `onCreated`, which opens it.
struct NewTerminalView: View {
    @State private var store: NewTerminalStore
    private let console: ConsoleStore
    private let onCreated: (ConsoleTerminal) -> Void
    @Environment(\.dismiss) private var dismiss

    init(
        hosts: [Host], console: ConsoleStore, initialHostID: Host.ID? = nil,
        onCreated: @escaping (ConsoleTerminal) -> Void
    ) {
        self.console = console
        self.onCreated = onCreated
        _store = State(
            initialValue: NewTerminalStore(
                hosts: hosts,
                initialHostID: initialHostID,
                workspaces: { console.workspaces(for: $0) },
                directory: { hostID, workspaceID in
                    TerminalListProjection(hosts: hosts, console: console)
                        .workspaces(filteredHostIDs: [hostID])
                        .first { $0.workspaceID == workspaceID }?
                        .directory
                        .map { console.launchDirectory(ofWorkspace: workspaceID, asked: $0, on: hostID) }
                },
                remoteHome: { try await console.remoteHomeDirectory(on: $0) },
                create: { destination, hostID in
                    switch destination {
                    case .existing(let request):
                        try await console.createShellTerminal(request, on: hostID)
                    case .newWorkspace(let workspace, let tabLabel):
                        try await console.createShellWorkspace(
                            workspace, tabLabel: tabLabel, on: hostID)
                    }
                },
                awaitTerminal: { await console.waitForTerminal($0, on: $1) },
                offersTabNames: { console.capabilities(for: $0).tabNames },
                offersDesktopAppNames: { console.capabilities(for: $0).namesNewWorkspaces }))
    }

    private var selectedWorkspaceTitle: String? {
        store.workspaces.first { $0.id == store.selectedWorkspaceID }?.label
    }

    var body: some View {
        NavigationStack {
            Form {
                Section("Host") {
                    StartHostPickers(
                        hosts: store.hostChoices,
                        selectedHost: $store.selectedHostConnection,
                        servers: store.serversForSelectedHost,
                        offersServerChoice: store.offersServerChoice,
                        selectedServerID: $store.selectedHostID)
                }

                Section {
                    StartWorkspacePicker(
                        workspaces: store.workspaces,
                        selectedWorkspaceID: store.target == .existingWorkspace
                            ? store.selectedWorkspaceID : nil,
                        directories: store.directories,
                        newDirectory: store.newWorkspaceDirectory.isEmpty
                            ? nil : store.newWorkspaceDirectory,
                        isNewWorkspaceSelected: store.target == .newWorkspace,
                        canBrowse: store.selectedHostID != nil,
                        onSelect: store.selectExistingWorkspace,
                        onSelectDirectory: store.selectDirectory,
                        onSelectNewWorkspace: store.selectNewWorkspace,
                        makeBrowser: makeDirectoryBrowser,
                        home: knownHome,
                        browsesDirectories: browsesDirectories,
                        directory: { store.openingDirectory(ofWorkspace: $0.id) })
                    if store.target == .newWorkspace {
                        if store.offersWorkspaceName {
                            TextField("Workspace name (optional)", text: $store.newWorkspaceLabel)
                                .autocorrectionDisabled()
                        }
                        if store.newWorkspaceDirectory.isEmpty {
                            Label("Directory: the Host's home directory", systemImage: "house")
                                .font(.callout)
                                .foregroundStyle(.secondary)
                        }
                    }
                } header: {
                    Text("Workspace")
                } footer: {
                    if store.target == .newWorkspace {
                        if store.offersWorkspaceName {
                            Text("Creates a fresh Workspace on the Host. An empty name uses the directory's name.")
                        } else {
                            Text("Creates a Workspace in this directory, named after its folder.")
                        }
                    } else if let selectedWorkspaceTitle {
                        Text("Opens a new shell tab in \(selectedWorkspaceTitle). Choose New Workspace in the menu to start somewhere else.")
                    }
                }

                if store.offersWorkspaceAndTabNames {
                    Section {
                        TextField("Tab name (optional)", text: $store.tabLabel)
                            .autocorrectionDisabled()
                            .textInputAutocapitalization(.never)
                    } header: {
                        Text("Tab")
                    } footer: {
                        Text("Leave empty to use the Server’s default tab name.")
                    }
                }

                if case .failed(let message) = store.state {
                    Section {
                        Label(message, systemImage: "exclamationmark.triangle")
                            .foregroundStyle(.errorInk)
                    }
                }
            }
            // The last footer ends clear of the sheet's rounded corners
            // when the form fits it.
            .contentMargins(.bottom, 20, for: .scrollContent)
            // A handful of rows, which a full form would leave a third
            // empty. The directory browser is a sheet of its own, so a
            // fitted form costs it no room.
            .consoleSheetPage()
            .task(id: store.selectedHostID) {
                if let hostID = store.selectedHostID { await console.checkDesktopApp(on: hostID) }
            }
            .navigationTitle("New Terminal")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                        .disabled(!store.canDismiss)
                }
                ToolbarItem(placement: .confirmationAction) {
                    if store.state == .creating {
                        ProgressView()
                    } else {
                        Button("Open") {
                            Task { await store.submit() }
                        }
                        .disabled(!store.canSubmit)
                    }
                }
            }
            .onChange(of: store.state) {
                guard case .created(let id) = store.state,
                    let terminal = console.terminals.first(where: { $0.id == id })
                else { return }
                dismiss()
                onCreated(terminal)
            }
            .interactiveDismissDisabled(!store.canDismiss)
        }
    }

    private var knownHome: String? {
        store.selectedHostID.flatMap { console.knownHomeDirectory(on: $0) }
    }

    private var browsesDirectories: Bool {
        store.selectedHostID.map { console.capabilities(for: $0).usesSSH } ?? true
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
