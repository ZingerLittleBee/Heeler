import Foundation
import HeelerExtensionCore
import HeelerCore

package enum ResumableProgram: String, CaseIterable, Hashable, Sendable {
    case claude
    case codex
    case agy
    case pi
    case omp
    case grok
    case opencode
    case droid
    case devin
    case amp

    package init(_ program: ChatProgram) {
        switch program {
        case .claude: self = .claude
        case .codex: self = .codex
        case .agy: self = .agy
        case .pi: self = .pi
        case .omp: self = .omp
        case .grok: self = .grok
        case .opencode: self = .opencode
        case .droid: self = .droid
        case .devin: self = .devin
        case .amp: self = .amp
        }
    }

    package init?(_ kind: SupportedAgentKind) {
        switch kind {
        case .claude: self = .claude
        case .codex: self = .codex
        case .antigravity: self = .agy
        case .pi: self = .pi
        case .omp: self = .omp
        case .grok: self = .grok
        case .opencode: self = .opencode
        case .droid: self = .droid
        case .devin: self = .devin
        case .amp: self = .amp
        default: return nil
        }
    }

    package var agentKind: SupportedAgentKind {
        switch self {
        case .claude: .claude
        case .codex: .codex
        case .agy: .antigravity
        case .pi: .pi
        case .omp: .omp
        case .grok: .grok
        case .opencode: .opencode
        case .droid: .droid
        case .devin: .devin
        case .amp: .amp
        }
    }

    package var chatProgram: ChatProgram {
        switch self {
        case .claude: .claude
        case .codex: .codex
        case .agy: .agy
        case .pi: .pi
        case .omp: .omp
        case .grok: .grok
        case .opencode: .opencode
        case .droid: .droid
        case .devin: .devin
        case .amp: .amp
        }
    }

    package var displayName: String { agentKind.displayName }

    package var keepsDirectory: Bool { self != .agy }

    package var switchesInPlace: Bool {
        switch self {
        case .claude, .codex, .agy, .omp, .grok, .droid, .devin: true
        case .pi, .opencode, .amp: false
        }
    }

    package func arguments(resuming sessionID: String) -> [String] {
        switch self {
        case .claude: ["--resume", sessionID]
        case .codex: ["--no-daemon", "resume", sessionID]
        case .agy: ["--conversation", sessionID]
        case .pi: ["--session", sessionID]
        case .omp: ["--resume", sessionID]
        case .grok: ["--resume", sessionID]
        case .opencode: ["-s", sessionID]
        case .droid: ["--resume", sessionID]
        case .devin: ["--process-model=in-process", "--resume", sessionID]
        case .amp: ["threads", "continue", sessionID]
        }
    }

    package func switchCommand(to sessionID: String) -> String {
        "/resume " + sessionID
    }
}

package struct ResumableConversation: Identifiable, Hashable, Sendable {
    package let program: ResumableProgram
    package let sessionID: String
    package var title: String?
    package var directory: String?
    package var modified: Date?
    package var accountDirectory: String?

    package var id: String { program.rawValue + ":" + sessionID }

    package init(
        program: ResumableProgram,
        sessionID: String,
        title: String? = nil,
        directory: String? = nil,
        modified: Date? = nil,
        accountDirectory: String? = nil
    ) {
        self.program = program
        self.sessionID = sessionID
        self.title = title
        self.directory = directory
        self.modified = modified
        self.accountDirectory = accountDirectory
    }
}

package enum ResumePlacement: Hashable, Sendable {
    case workspace(id: String, directory: String?)
    case newWorkspace(directory: String)

    package var directory: String? {
        switch self {
        case .workspace(_, let directory): directory
        case .newWorkspace(let directory): directory
        }
    }
}

extension ConsoleStore {
    package func resumePlacement(
        forDirectory directory: String, on hostID: Host.ID, home: String?
    ) -> ResumePlacement {
        let comparable = { (path: String) in RemoteHostPath.abbreviatingHome(Self.trimmedDirectory(path), home: home) }
        let wanted = comparable(directory)
        let candidates = workspaces(for: hostID)
        let matching =
            candidates.first { workspace in
                [workspace.launchDirectory, workspace.checkoutPath].contains { $0.map(comparable) == wanted }
            }
            ?? candidates.first { workspace in
                rootDirectory(ofWorkspace: workspace.id, on: hostID).map(comparable) == wanted
            }
        if let matching { return .workspace(id: matching.id, directory: directory) }
        return .newWorkspace(directory: directory)
    }

    package func resumePlacement(
        for conversation: ResumableConversation, on hostID: Host.ID, home: String?
    ) -> ResumePlacement? {
        guard conversation.program.keepsDirectory, let directory = conversation.directory else { return nil }
        return resumePlacement(forDirectory: directory, on: hostID, home: home)
    }

    @discardableResult
    package func resume(
        _ conversation: ResumableConversation, at placement: ResumePlacement, on hostID: Host.ID
    ) async throws -> Agent {
        let kind = conversation.program.agentKind
        var environment: [String: String] = [:]
        if let accountDirectory = conversation.accountDirectory {
            guard let variable = try await accountVariable(for: kind, on: hostID) else {
                throw ResumeFailure(message: LaunchPreset.Problem.noFolderVariable(kind).message)
            }
            environment[variable] = accountDirectory
        }
        let name = StartAgentStore.defaultAgentName(for: kind, taken: takenAgentNames(on: hostID))
        let arguments = conversation.program.arguments(resuming: conversation.sessionID)
        let started: Agent
        switch placement {
        case .workspace(let workspaceID, let directory):
            started = try await startAgent(
                AgentLaunchRequest(
                    kind: kind.rawValue, name: name, arguments: arguments, workspaceID: workspaceID,
                    cwd: directory, environment: environment),
                on: hostID)
        case .newWorkspace(let directory):
            started = try await startAgentInNewWorkspace(
                AgentLaunchRequest(kind: kind.rawValue, name: name, arguments: arguments, environment: environment),
                workspace: NewWorkspaceSpec(directory: directory),
                on: hostID)
        }
        seedResume(
            ConsoleAgent.ID(hostID: hostID, paneID: started.paneID), program: conversation.program,
            sessionID: conversation.sessionID,
            transcriptRoot: Self.resumeTranscriptRoot(
                for: conversation.program.chatProgram, accountDirectory: conversation.accountDirectory))
        rememberResume(
            of: started, on: hostID, program: conversation.program.chatProgram, sessionID: conversation.sessionID)
        return started
    }

    package func seedResume(
        _ id: ConsoleAgent.ID, program: ResumableProgram, sessionID: String, transcriptRoot: String? = nil
    ) {
        let naming = program.chatProgram.sessionNaming
        endedResumes.seed(
            id,
            with: AgentSessionInfo(agent: naming.agent, kind: .id, source: naming.source, value: sessionID),
            isNewLaunch: false,
            transcriptRoot: transcriptRoot)
    }

    package nonisolated static func resumeTranscriptRoot(for program: ChatProgram, accountDirectory: String?) -> String? {
        guard let root = normalizedTranscriptRoot(accountDirectory) else { return nil }
        switch program {
        case .claude, .codex, .grok, .agy:
            return root
        case .pi, .omp:
            return RemoteFilePath.join(root, "sessions")
        case .opencode, .droid, .devin, .amp:
            return nil
        }
    }

    private func rootDirectory(ofWorkspace workspaceID: String, on hostID: Host.ID) -> String? {
        terminals(on: hostID, workspaceID: workspaceID)
            .min { ($0.tabPosition ?? .max, $0.snapshotOrder) < ($1.tabPosition ?? .max, $1.snapshotOrder) }?
            .pane.cwd
    }

    private static func trimmedDirectory(_ path: String) -> String {
        var path = path
        while path.count > 1, path.hasSuffix("/") { path.removeLast() }
        return path
    }
}

package struct ResumeFailure: LocalizedError, Equatable {
    package let message: String

    package var errorDescription: String? { message }

    package init(
        message: String
    ) {
        self.message = message
    }
}
