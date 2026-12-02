import Foundation
import Observation

struct ChatResumeTarget: Equatable, Sendable {
    let program: ResumableProgram
    let sessionID: String
    let cachedReference: ConversationReference
    var configRoot: String?
    var directory: String?

    static func configRoot(ofTranscript path: String, program: ResumableProgram) -> String? {
        let parts = path.split(separator: "/", omittingEmptySubsequences: false).map(String.init)
        let kept: [String]
        switch program {
        case .claude:
            guard parts.count > 3, parts[parts.count - 3] == "projects" else { return nil }
            kept = Array(parts.dropLast(3))
        case .codex:
            if parts.count > 5, parts[parts.count - 5] == "sessions" {
                kept = Array(parts.dropLast(5))
            } else if parts.count > 2, parts[parts.count - 2] == "archived_sessions" {
                kept = Array(parts.dropLast(2))
            } else {
                return nil
            }
        case .agy:
            return nil
        }
        let root = kept.joined(separator: "/")
        return root.isEmpty ? nil : root
    }

    static func defaultRoot(of program: ResumableProgram, home: String) -> String {
        switch program {
        case .claude: RemoteFilePath.join(home, ".claude")
        case .codex: RemoteFilePath.join(home, ".codex")
        case .agy: RemoteFilePath.join(home, AgyTranscriptLocator.defaultRoot)
        }
    }
}

enum EndedResumePhase: Equatable, Sendable {
    case resuming(command: String)
    case failed(String)
    case continuesIn(ConsoleAgent.ID)
}

struct EndedResumeOffer: Equatable, Sendable {
    let program: ResumableProgram
    let hostName: String
    let phase: EndedResumePhase?
}

struct ChatResumeMark: Equatable, Sendable {
    let id: UUID
    let date: Date
    let afterEntryID: ChatEntryID?

    static func marking(_ entries: [ChatEntry], with marks: [ChatResumeMark]) -> [ChatEntry] {
        guard !marks.isEmpty else { return entries }
        var marked = entries
        for mark in marks.sorted(by: { $0.date < $1.date }) {
            let index: Int
            if let anchor = mark.afterEntryID {
                guard let found = marked.lastIndex(where: { $0.id == anchor }) else { continue }
                index = marked.index(after: found)
            } else {
                index = marked.startIndex
            }
            let offset = index > marked.startIndex ? marked[index - 1].sourceOffset : (marked.first?.sourceOffset ?? 0)
            marked.insert(
                ChatEntry(
                    id: ChatEntryID("heeler.resumed." + mark.id.uuidString), sourceOffset: offset,
                    content: .divider(ChatDivider(kind: .resumed, date: mark.date))),
                at: index)
        }
        return marked
    }
}

@MainActor
@Observable
final class EndedAgentResumes {
    private(set) var phases: [ConsoleAgent.ID: EndedResumePhase] = [:]
    private(set) var marks: [ConsoleAgent.ID: [ChatResumeMark]] = [:]
    @ObservationIgnored var held: [ConsoleAgent.ID: ConsoleAgent] = [:]
    @ObservationIgnored var closedByUser: Set<ConsoleAgent.ID> = []
    @ObservationIgnored private(set) var seeds: [ConsoleAgent.ID: AgentSessionInfo] = [:]

    var isResuming: Bool {
        phases.values.contains { phase in
            if case .resuming = phase { return true }
            return false
        }
    }

    func setPhase(_ phase: EndedResumePhase?, for id: ConsoleAgent.ID) {
        if phases[id] != phase { phases[id] = phase }
    }

    func addMark(_ mark: ChatResumeMark, for id: ConsoleAgent.ID) {
        marks[id, default: []].append(mark)
    }

    func removeMark(_ markID: UUID, for id: ConsoleAgent.ID) {
        guard let kept = marks[id]?.filter({ $0.id != markID }) else { return }
        marks[id] = kept.isEmpty ? nil : kept
    }

    func moveMarks(from id: ConsoleAgent.ID, to next: ConsoleAgent.ID, adding mark: ChatResumeMark) {
        marks[next] = (marks[id] ?? []) + [mark]
    }

    func seed(_ id: ConsoleAgent.ID, with session: AgentSessionInfo) {
        seeds[id] = session
    }

    func clearSettledPhases(listed: Set<ConsoleAgent.ID>) {
        let settled = phases.filter { id, phase in
            if case .resuming = phase { return false }
            return listed.contains(id)
        }
        for id in settled.keys { phases[id] = nil }
    }

    func retainSeeds(_ keep: (ConsoleAgent.ID) -> Bool) {
        guard !seeds.isEmpty else { return }
        let kept = seeds.filter { keep($0.key) }
        if kept.count != seeds.count { seeds = kept }
    }
}

extension ConsoleStore {
    func endedResumeOffer(for agent: ConsoleAgent, program: ChatProgram) -> EndedResumeOffer? {
        guard let resumable = ResumableProgram(program) else { return nil }
        let phase = endedResumes.phases[agent.id]
        let hostName = hostName(for: agent.hostID) ?? ""
        if case .continuesIn? = phase, departedAgents.contains(where: { $0.id == agent.id }) {
            return EndedResumeOffer(program: resumable, hostName: hostName, phase: phase)
        }
        guard let departure = chatDeparture(of: agent.id), departure != .restarting,
            let store = openChatStore(for: agent.id), store.program == program,
            store.resumeTarget?.program == resumable,
            store.conversation.showsTimeline(hasPendingEchoes: false)
        else { return nil }
        let capabilities = capabilities(for: agent.hostID)
        guard capabilities.startsAgents || (departure == .shell && capabilities.restartsAgentsInShell) else {
            return nil
        }
        return EndedResumeOffer(program: resumable, hostName: hostName, phase: phase)
    }

    func resumeMarks(for id: ConsoleAgent.ID) -> [ChatResumeMark] {
        endedResumes.marks[id] ?? []
    }

    func resumeEndedAgent(_ agent: ConsoleAgent, program: ChatProgram) async -> ConsoleAgent.ID? {
        let id = agent.id
        let hostID = agent.hostID
        if case .resuming? = endedResumes.phases[id] { return nil }
        if case .continuesIn(let next)? = endedResumes.phases[id] { return next }
        guard let departure = chatDeparture(of: id), departure != .restarting,
            let store = openChatStore(for: id), let target = store.resumeTarget,
            ResumableProgram(program) == target.program
        else { return nil }
        if let open = agentFollowing(target, on: hostID, excluding: id) {
            endedResumes.setPhase(.continuesIn(open), for: id)
            return open
        }
        let capabilities = capabilities(for: hostID)
        var restart = AgentRestart(program: target.program, sessionID: target.sessionID)
        endedResumes.setPhase(.resuming(command: restart.shownCommand), for: id)
        let mark = ChatResumeMark(id: UUID(), date: .now, afterEntryID: store.conversation.transcript.entries.last?.id)
        await store.saveConversation()
        var markedInPlace = false
        do {
            if let directory = await accountDirectory(for: target, files: store.hostFiles, onWindows: isNativeWindows(hostID)) {
                let kind = target.program.agentKind
                guard let variable = try await accountVariable(for: kind, on: hostID) else {
                    throw ResumeFailure(message: LaunchPreset.Problem.noFolderVariable(kind).message)
                }
                restart.accountVariable = variable
                restart.accountDirectory = directory
            }
            let inPlace =
                departure == .shell && capabilities.restartsAgentsInShell
                && (restart.environment.isEmpty || capabilities.typesShellCommands)
            if inPlace {
                endedResumes.addMark(mark, for: id)
                markedInPlace = true
                let kind = target.program.agentKind
                let name = agent.agent.name ?? StartAgentStore.defaultAgentName(for: kind, taken: takenAgentNames(on: hostID))
                try await restartAgent(restart, named: name, inPane: agent.agent.paneID, on: hostID)
                markedInPlace = false
                guard await waitUntilListed(id) else {
                    throw ResumeFailure(message: Self.resumeDidNotStart(target.program))
                }
                endedResumes.setPhase(nil, for: id)
                return id
            }
            guard capabilities.startsAgents else { throw ResumeFailure(message: Self.resumeNeedsNewAgent) }
            let placement: ResumePlacement
            if workspaces(for: hostID).contains(where: { $0.id == agent.agent.workspaceID }) {
                placement = .workspace(id: agent.agent.workspaceID, directory: target.directory)
            } else if let directory = target.directory {
                placement = .newWorkspace(directory: directory)
            } else {
                throw ResumeFailure(message: Self.resumeHasNoDirectory)
            }
            let conversation = ResumableConversation(
                program: target.program, sessionID: target.sessionID, directory: target.directory,
                accountDirectory: restart.accountDirectory)
            let started = try await resume(conversation, at: placement, on: hostID)
            let next = ConsoleAgent.ID(hostID: hostID, paneID: started.paneID)
            let naming = target.program.chatProgram.sessionNaming
            endedResumes.seed(
                next,
                with: AgentSessionInfo(
                    agent: naming.agent, kind: .id, source: naming.source, value: target.cachedReference.sessionID))
            endedResumes.moveMarks(from: id, to: next, adding: mark)
            endedResumes.setPhase(.continuesIn(next), for: id)
            _ = await waitUntilListed(next)
            return next
        } catch {
            if markedInPlace { endedResumes.removeMark(mark.id, for: id) }
            endedResumes.setPhase(.failed(error.localizedDescription), for: id)
            return nil
        }
    }

    private func agentFollowing(
        _ target: ChatResumeTarget, on hostID: Host.ID, excluding id: ConsoleAgent.ID
    ) -> ConsoleAgent.ID? {
        agents.first { listed in
            guard listed.hostID == hostID, listed.id != id else { return false }
            if openChatStore(for: listed.id)?.resumeTarget?.sessionID == target.sessionID { return true }
            guard case .bound(let reference) = ConversationReference.resolve(listed.agent.agentSession) else {
                return false
            }
            return reference.program == target.program.chatProgram
                && ConversationReference.canonicalUUID(reference.sessionID) == target.sessionID
        }?.id
    }

    private func waitUntilListed(_ id: ConsoleAgent.ID) async -> Bool {
        let deadline = ContinuousClock.now + .seconds(30)
        while ContinuousClock.now < deadline {
            if listedAgentIDs.contains(id) { return true }
            do {
                try await Task.sleep(for: .milliseconds(250))
            } catch {
                break
            }
        }
        return listedAgentIDs.contains(id)
    }

    private func accountDirectory(
        for target: ChatResumeTarget, files: ChatHostFiles, onWindows: Bool
    ) async -> String? {
        guard let root = target.configRoot.map(Self.trimmedRoot) else { return nil }
        let isDefault: Bool
        if let home = try? await files.home() {
            let defaultRoot = ChatResumeTarget.defaultRoot(of: target.program, home: home)
            isDefault =
                Self.trimmedRoot(RemoteFilePath.windowsForSFTP(defaultRoot))
                == Self.trimmedRoot(RemoteFilePath.windowsForSFTP(root))
        } else {
            isDefault = root.hasSuffix(ChatResumeTarget.defaultRoot(of: target.program, home: ""))
        }
        guard !isDefault else { return nil }
        return onWindows ? Self.windowsPath(root) : root
    }

    private static func trimmedRoot(_ path: String) -> String {
        var path = path
        while path.count > 1, path.hasSuffix("/") { path.removeLast() }
        return path
    }

    private static func windowsPath(_ path: String) -> String {
        let characters = Array(path.prefix(4))
        guard characters.count == 4, characters[0] == "/", characters[1].isASCII, characters[1].isLetter,
            characters[2] == ":", characters[3] == "/"
        else { return path }
        return String(path.dropFirst()).replacingOccurrences(of: "/", with: "\\")
    }

    private static func resumeDidNotStart(_ program: ResumableProgram) -> String {
        String(localized: "\(program.displayName) didn't start in the terminal. Open Terminal to see what happened, then try again.")
    }

    private static let resumeNeedsNewAgent = String(
        localized: "This Host can't start an Agent for the conversation. Open Terminal to resume it there.")

    private static let resumeHasNoDirectory = String(
        localized: "Heeler doesn't know which folder the conversation ran in. Open Terminal to resume it there.")
}
