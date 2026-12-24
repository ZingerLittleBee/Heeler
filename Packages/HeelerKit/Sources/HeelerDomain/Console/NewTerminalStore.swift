import Foundation
import Observation
import HeelerCore

/// The Terminals tab's New Terminal sheet (#316): pick a Host and a
/// Workspace, or a new Workspace at a remote directory, optionally name the
/// tab, and open a plain shell there. Mirrors New Agent's Workspace choice
/// without any Agent fields.
@MainActor
@Observable
package final class NewTerminalStore {
    package enum State: Equatable {
        case editing
        case creating
        case created(ConsoleTerminal.ID)
        case failed(String)
    }

    package enum Target: Equatable {
        case existingWorkspace
        case newWorkspace
    }

    /// What `submit()` dispatches: a tab in an existing Workspace, or a
    /// Workspace whose root pane is the shell.
    package enum Destination: Equatable, Sendable {
        case existing(ShellTerminalCreationRequest)
        case newWorkspace(NewWorkspaceSpec, tabLabel: String?)
    }

    package let hosts: [Host]
    package let hostChoices: [LaunchHostChoice]

    package var selectedHostID: Host.ID? {
        didSet {
            directories.connection = selectedHostConnection
            guard selectedHostID != oldValue else { return }
            pickedWorkspaceID = nil
            target = .existingWorkspace
            newWorkspaceDirectory = ""
            newWorkspaceLabel = ""
        }
    }

    package var selectedHostChoice: LaunchHostChoice? {
        guard let selectedHostID else { return nil }
        return hostChoices.first { choice in
            choice.servers.contains { $0.id == selectedHostID }
        }
    }

    package var serversForSelectedHost: [Host] {
        selectedHostChoice?.servers ?? []
    }

    package var offersServerChoice: Bool {
        serversForSelectedHost.count > 1
    }

    package var selectedHostConnection: HostMachine.Connection? {
        get { selectedHostChoice?.id }
        set {
            guard let newValue else {
                selectedHostID = nil
                return
            }
            selectHost(newValue)
        }
    }

    package func selectHost(_ connection: HostMachine.Connection) {
        guard let choice = hostChoices.first(where: { $0.id == connection }),
            selectedHostChoice?.id != connection
        else { return }
        selectedHostID = choice.servers.first?.id
    }

    /// The picked Workspace while it still exists, else the Host's first in
    /// herdr's order; nil while the Host reports none.
    package var selectedWorkspaceID: String? {
        let available = workspaces
        if let pickedWorkspaceID, available.contains(where: { $0.id == pickedWorkspaceID }) {
            return pickedWorkspaceID
        }
        return available.first?.id
    }

    package private(set) var target: Target = .existingWorkspace
    package private(set) var newWorkspaceDirectory = ""
    package var newWorkspaceLabel = ""
    package var tabLabel = ""
    package private(set) var state: State = .editing

    private var pickedWorkspaceID: String?
    private var isCreating = false
    private let workspacesProvider: (Host.ID) -> [ConsoleWorkspace]
    private let directory: (Host.ID, String) -> String?
    private let remoteHome: (Host.ID) async throws -> String
    private let create: (Destination, Host.ID) async throws -> ShellTerminalIdentity
    private let awaitTerminal: (ShellTerminalIdentity, Host.ID) async -> ConsoleTerminal?
    /// Whether a Host's desktop app could apply a typed Workspace name now.
    private let offersTabNames: (Host.ID) -> Bool
    private let offersDesktopAppNames: (Host.ID) -> Bool
    package let directories: WorkspaceDirectories

    package init(
        hosts: [Host],
        initialHostID: Host.ID? = nil,
        initialWorkspaceID: String? = nil,
        workspaces: @escaping (Host.ID) -> [ConsoleWorkspace],
        directory: @escaping (Host.ID, String) -> String?,
        remoteHome: @escaping (Host.ID) async throws -> String,
        create: @escaping (Destination, Host.ID) async throws -> ShellTerminalIdentity,
        awaitTerminal: @escaping (ShellTerminalIdentity, Host.ID) async -> ConsoleTerminal?,
        recents: RecentLaunchStore = RecentLaunchStore(),
        offersTabNames: ((Host.ID) -> Bool)? = nil,
        offersDesktopAppNames: @escaping (Host.ID) -> Bool = { _ in false }
    ) {
        let hostChoices = LaunchHostChoice.grouped(hosts)
        self.offersTabNames = offersTabNames ?? { id in hosts.first { $0.id == id }?.capabilities.tabNames == true }
        self.offersDesktopAppNames = offersDesktopAppNames
        self.directories = WorkspaceDirectories(recents: recents)
        self.hosts = hosts
        self.hostChoices = hostChoices
        self.workspacesProvider = workspaces
        self.directory = directory
        self.remoteHome = remoteHome
        self.create = create
        self.awaitTerminal = awaitTerminal
        selectedHostID =
            initialHostID.flatMap { id in hosts.contains { $0.id == id } ? id : nil }
            ?? (hostChoices.count == 1 ? hostChoices.first?.servers.first?.id : nil)
        pickedWorkspaceID = initialWorkspaceID
        directories.connection = selectedHostConnection
    }

    /// The selected Host's Workspaces in herdr's order.
    package var workspaces: [ConsoleWorkspace] {
        guard let selectedHostID else { return [] }
        return workspacesProvider(selectedHostID).sorted { $0.order < $1.order }
    }

    package func openingDirectory(ofWorkspace workspaceID: String) -> String? {
        selectedHostID.flatMap { directory($0, workspaceID) }
    }

    /// Whether the form asks for Workspace and tab names.
    package var offersWorkspaceAndTabNames: Bool {
        selectedHostID.map(offersTabNames) ?? true
    }

    /// Whether New Workspace asks for a name. A herdr-core Host has none of its
    /// own, so only while its desktop app can apply one.
    package var offersWorkspaceName: Bool {
        offersWorkspaceAndTabNames || selectedHostID.map(offersDesktopAppNames) == true
    }

    package var canSubmit: Bool {
        guard selectedHostID != nil, state != .creating else { return false }
        return target == .newWorkspace || selectedWorkspaceID != nil
    }

    package var canDismiss: Bool { state != .creating }

    package func selectExistingWorkspace(_ id: String) {
        guard workspaces.contains(where: { $0.id == id }) else { return }
        pickedWorkspaceID = id
        target = .existingWorkspace
    }

    /// A name-only New Workspace opens in the Host's home directory.
    package func selectNewWorkspace() {
        target = .newWorkspace
    }

    package var initialBrowseDirectory: String? {
        Self.nonEmptyTrimmed(newWorkspaceDirectory).flatMap { RemoteHostPath.isAbsolute($0) ? $0 : nil }
    }

    package func selectDirectory(_ path: String) {
        guard RemoteHostPath.isAbsolute(path) else { return }
        newWorkspaceDirectory = path
        directories.use(path)
        target = .newWorkspace
    }

    package func submit() async {
        guard canSubmit, !isCreating, let hostID = selectedHostID else { return }
        isCreating = true
        defer { isCreating = false }
        state = .creating
        do {
            let destination = try await destination(on: hostID)
            let identity = try await create(destination, hostID)
            guard let terminal = await awaitTerminal(identity, hostID) else {
                state = .failed(String(localized: "The terminal was created, but its Workspace hasn't refreshed yet."))
                return
            }
            state = .created(terminal.id)
        } catch let failure as SubmitFailure {
            state = .failed(failure.message)
        } catch {
            state = .failed(AgentOpenTerminalStore.presentation(for: error).message)
        }
    }

    private struct SubmitFailure: Error {
        let message: String
    }

    /// Resolves the directory the shell opens in. An existing Workspace uses
    /// the one it vouches for; only when it reports none, or for a
    /// name-only New Workspace, does the Host's home directory stand in.
    private func destination(on hostID: Host.ID) async throws -> Destination {
        let label = offersTabNames(hostID) ? Self.nonEmptyTrimmed(tabLabel) : nil
        switch target {
        case .existingWorkspace:
            guard let workspaceID = selectedWorkspaceID else {
                throw SubmitFailure(message: String(localized: "Choose a Workspace."))
            }
            let known = directory(hostID, workspaceID)
            let cwd = if let known { known } else { try await home(on: hostID) }
            return .existing(
                ShellTerminalCreationRequest(workspaceID: workspaceID, cwd: cwd, label: label))
        case .newWorkspace:
            let browsed = Self.nonEmptyTrimmed(newWorkspaceDirectory)
            let cwd = if let browsed { browsed } else { try await home(on: hostID) }
            return .newWorkspace(
                NewWorkspaceSpec(
                    directory: cwd,
                    label: offersWorkspaceName ? Self.nonEmptyTrimmed(newWorkspaceLabel) : nil),
                tabLabel: label)
        }
    }

    private func home(on hostID: Host.ID) async throws -> String {
        let home: String
        do {
            home = try await remoteHome(hostID)
        } catch {
            throw SubmitFailure(message: StartAgentStore.homeProbeMessage(for: error))
        }
        guard RemoteHostPath.isAbsolute(home) else {
            throw SubmitFailure(message: String(localized: "The Host's home directory is not a usable path: \(home)"))
        }
        return home
    }

    private static func nonEmptyTrimmed(_ value: String) -> String? {
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }
}
