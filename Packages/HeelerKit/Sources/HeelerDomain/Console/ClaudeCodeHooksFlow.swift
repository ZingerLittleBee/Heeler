import Foundation
import Observation
import HeelerCore
import HeelerChatCore

/// Host detail's Claude Code hooks on a tmux Host (ADR 0046): each configuration
/// root, the default one and each Claude Code Account's (ADR 0037), whether its
/// user settings run Heeler's script, and the change that adds or removes them,
/// shown before anything is written. Both go through the harness configuration
/// edit module. Removing takes out the entries that run Heeler's script,
/// whichever device added them, so this device keeps no record of either.
@MainActor
@Observable
package final class ClaudeCodeHooksFlow {
    package struct Root: Equatable, Identifiable, Sendable {
        /// Nil for the default root.
        package let accountName: String?
        package let path: String

        package var id: String { path }
        package var settingsPath: String { ClaudeCodeHooks.settingsPath(root: path) }

        package init(
            accountName: String?,
            path: String
        ) {
            self.accountName = accountName
            self.path = path
        }
    }

    package enum Phase: Equatable {
        case loading
        case loaded
        case failed(String)
    }

    package enum RootState: Equatable {
        case reading
        /// Nil when the file can't be read with certainty.
        case read(ClaudeCodeHooks.Presence?)
        case review(HarnessConfigPendingChange, adding: Bool)
        case writing
        case refused(String)
        case failed(String)
    }

    package enum Purpose: Sendable {
        case status
        case answers
    }

    package let purpose: Purpose
    package private(set) var phase: Phase = .loading
    package private(set) var roots: [Root] = []
    package private(set) var states: [Root.ID: RootState] = [:]
    /// The Host's Account file couldn't be read, so only the default root shows.
    package private(set) var accountsUnreadable = false

    private var locations: HostHelperProbe.Locations?
    private var loadTask: Task<Void, Never>?

    /// Heeler's own folder, which an addition places the script and the
    /// settings a launch passes in. Nil until the Host says where.
    package var scriptFolder: String? {
        purpose == .status ? locations.map { ClaudeCodeHooks.folder(dataHome: $0.dataHome) } : nil
    }
    private let services: @MainActor @Sendable () async throws -> any HostServices
    private let locate: @MainActor @Sendable () async throws -> HostHelperProbe.Locations
    private let place: @MainActor @Sendable () async throws -> Void

    /// `locate` finds the Host's home and data home; `place` puts Heeler's script
    /// and the stored tmux paths it runs on the Host.
    package init(
        purpose: Purpose = .status,
        services: @escaping @MainActor @Sendable () async throws -> any HostServices,
        locate: @escaping @MainActor @Sendable () async throws -> HostHelperProbe.Locations,
        place: @escaping @MainActor @Sendable () async throws -> Void
    ) {
        self.purpose = purpose
        self.services = services
        self.locate = locate
        self.place = place
    }

    /// The Accounts are the Host's, in the Host Helper's folder, as on a herdr-core Host.
    package static func accountFile(dataHome: String) -> String {
        RemoteFilePath.join(dataHome, HostHelperScript.helperDirectorySuffix, UsageAccountFile.fileName)
    }

    /// Reads the roots on first appearance, and finishes any root left reading
    /// after a cancelled read.
    package func loadIfNeeded() async {
        switch phase {
        case .loading:
            await load()
        case .loaded:
            for root in roots where (states[root.id] ?? .reading) == .reading {
                guard !Task.isCancelled else { return }
                await read(root)
            }
        case .failed:
            break
        }
    }

    /// Lists the roots and reads each one's settings before marking the flow
    /// loaded. Writes nothing. A load already under way is the one that answers.
    package func load() async {
        guard !Task.isCancelled else { return }
        if loadTask == nil {
            let previousPhase = phase
            phase = .loading
            loadTask = Task {
                defer { loadTask = nil }
                await performLoad(previousPhase: previousPhase)
            }
        }
        await loadTask?.value
    }

    private func performLoad(previousPhase: Phase) async {
        do {
            let locations = try await locate()
            let editor = HarnessConfigEditor(files: try await services())
            var roots = [Root(accountName: nil, path: RemoteFilePath.join(locations.home, ".claude"))]
            let unreadable: Bool
            do {
                let data =
                    switch purpose {
                    case .status: try await editor.read(Self.accountFile(dataHome: locations.dataHome))
                    case .answers: try await Self.accounts(try await services())
                    }
                let file = try UsageAccountFile.decode(data)
                for account in file.accounts(for: .claude) where !roots.contains(where: { $0.path == account.directory }) {
                    roots.append(Root(accountName: account.name, path: account.directory))
                }
                unreadable = false
            } catch where HarnessConfigEditMessage.isCancellation(error) {
                throw error
            } catch {
                unreadable = true
            }
            var nextStates: [Root.ID: RootState] = [:]
            for root in roots {
                nextStates[root.id] = try await readState(of: root, locations: locations)
            }
            self.locations = locations
            self.roots = roots
            states = nextStates
            accountsUnreadable = unreadable
            phase = .loaded
        } catch where HarnessConfigEditMessage.isCancellation(error) {
            phase = previousPhase
        } catch {
            phase = .failed(HarnessConfigEditMessage.text(for: error))
        }
    }

    /// Shows the change that adds Heeler's hooks to the root's settings, or takes
    /// them out. Writes nothing.
    package func review(_ root: Root, adding: Bool) async {
        guard let locations else { return }
        let previous = states[root.id]
        states[root.id] = .reading
        let script = script(in: locations)
        let edit =
            switch purpose {
            case .status:
                adding ? ClaudeCodeHooks.addition(root: root.path, script: script) : ClaudeCodeHooks.removal(root: root.path)
            case .answers:
                adding ? ClaudeAnswerHooks.addition(root: root.path, script: script) : ClaudeAnswerHooks.removal(root: root.path)
            }
        do {
            switch try await HarnessConfigEditor(files: try await services()).propose(edit) {
            case .change(let change): states[root.id] = .review(change, adding: adding)
            case .alreadyApplied: await read(root)
            case .refused(_, let reason, _): states[root.id] = .refused(reason)
            }
        } catch where HarnessConfigEditMessage.isCancellation(error) {
            states[root.id] = previous ?? .reading
        } catch {
            states[root.id] = .failed(HarnessConfigEditMessage.text(for: error))
        }
    }

    /// The user's word: writes exactly what was shown, if the file still holds
    /// what was read. An addition places the script first, so no settings file
    /// ever runs one that isn't there.
    package func accept(_ root: Root) async {
        guard case .review(let change, let adding) = states[root.id] else { return }
        states[root.id] = .writing
        do {
            if adding { try await place() }
            _ = try await HarnessConfigEditor(files: try await services()).apply(change)
            await read(root)
        } catch {
            states[root.id] = .failed(HarnessConfigEditMessage.text(for: error))
        }
    }

    /// Leaves a review or a message, and reads the file again.
    package func dismiss(_ root: Root) async {
        await read(root)
    }

    private static func accounts(_ services: any HostServices) async throws -> Data? {
        guard let files = services as? any HostNotificationFiles else {
            throw TransportError.hostFeatureUnavailable(feature: String(localized: "Chat"))
        }
        return try await files.readUsageAccountFile()
    }

    private func script(in locations: HostHelperProbe.Locations) -> String {
        switch purpose {
        case .status: ClaudeCodeHooks.scriptPath(dataHome: locations.dataHome)
        case .answers: ClaudeAnswerHooks.scriptPath(home: locations.home)
        }
    }

    private func read(_ root: Root) async {
        guard let locations else { return }
        let previous = states[root.id]
        states[root.id] = .reading
        do {
            states[root.id] = try await readState(of: root, locations: locations)
        } catch {
            if case .read = previous { states[root.id] = previous }
        }
    }

    private func readState(of root: Root, locations: HostHelperProbe.Locations) async throws -> RootState {
        do {
            let current = try await HarnessConfigEditor(files: try await services()).read(root.settingsPath)
            let script = script(in: locations)
            return .read(
                purpose == .status
                    ? ClaudeCodeHooks.presence(in: current, script: script)
                    : ClaudeAnswerHooks.presence(in: current, script: script))
        } catch where HarnessConfigEditMessage.isCancellation(error) {
            throw error
        } catch let error as HarnessConfigEditError {
            return error == .tooLarge || error == .unreadable ? .read(nil) : .failed(HarnessConfigEditMessage.text(for: error))
        } catch {
            return .failed(HarnessConfigEditMessage.text(for: error))
        }
    }
}
