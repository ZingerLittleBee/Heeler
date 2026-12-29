import Foundation
import HeelerExtensionCore
import HeelerCore
import HeelerChatCore

@MainActor
package final class HerdrTUIClaudeSession {
    private struct Process {
        let pid: String
        let start: String
        let configRoot: String
        let isDefaultFolder: Bool
    }

    private struct Move {
        let reported: ConversationReference
        let session: AgentSessionInfo
    }

    private struct Launched {
        let launcher: String
        let pid: String
    }

    private var binder: HerdrCoreSessionBinder
    private let processInfo: @Sendable () async throws -> PaneProcessInfo
    private var process: Process?
    private var launched: Launched?
    private var move: Move?
    private var configRoots: [String: String] = [:]
    private let identityCache = ProcessIdentityCache()

    package init(
        files: ChatHostFiles,
        processInfo: @escaping @Sendable () async throws -> PaneProcessInfo,
        processes: @escaping @Sendable (HostProcessReader.Request) async throws -> [String: HostProcessReader.Facts]
    ) {
        binder = HerdrCoreSessionBinder(program: .claude, processes: processes, files: files, clearLabels: { _ in })
        self.processInfo = processInfo
    }

    package func follow(_ record: Agent, onWindows: Bool = false) async -> Agent {
        binder.hostSystem = onWindows ? .windows : .other
        guard let reported = record.agentSession,
            case .bound(let reference) = ConversationReference.resolve(reported), reference.program == .claude
        else { return record }
        if let live = try? await liveSession(title: record.title) {
            let agrees = ConversationReference(program: .claude, sessionID: live.sessionID).namesSameSession(as: reference)
            if agrees {
                move = nil
            } else {
                move = Move(
                    reported: reference,
                    session: AgentSessionInfo(
                        agent: reported.agent, kind: .id, source: reported.source, value: live.sessionID))
            }
            configRoots[live.sessionID] = agrees && live.isDefaultFolder ? nil : live.configRoot
        } else if move?.reported != reference {
            move = nil
        }
        return move.map { record.applyingAgentSession($0.session) } ?? record
    }

    package func configRoot(for reference: ConversationReference) -> String? {
        configRoots[reference.sessionID]
    }

    private func liveSession(title: String) async throws -> (sessionID: String, configRoot: String, isDefaultFolder: Bool)? {
        guard let pid = try await claudeCodePID() else { return nil }
        if let process, process.pid == pid, launched?.pid != pid,
            let found = try await entry(of: process, title: title)
        {
            return found
        }
        let facts = try await binder.processes(
            .init(pids: [pid], readsStart: true, valuesOf: binder.processAsk.values))
        guard let facts = facts[pid], case .value(let start) = facts.start,
            let configRoot = binder.transcriptRoot(of: facts)
        else {
            launched = nil
            return nil
        }
        let read = Process(
            pid: pid, start: start, configRoot: configRoot,
            isDefaultFolder: Self.isDefaultFolder(configRoot, facts: facts))
        process = read
        return try await entry(of: read, title: title)
    }

    private func entry(of process: Process, title: String) async throws
        -> (sessionID: String, configRoot: String, isDefaultFolder: Bool)?
    {
        let session = try await ProcessIdentityCache.withCache(identityCache) {
            try await binder.claudeSession(
                under: process.configRoot, pid: process.pid, start: process.start, title: title)
        }
        guard case .shown(let sessionID, _)? = session else { return nil }
        return (sessionID, process.configRoot, process.isDefaultFolder)
    }

    private static func isDefaultFolder(_ configRoot: String, facts: HostProcessReader.Facts) -> Bool {
        guard case .value(let home)? = facts.variables[HerdrCoreSessionBinder.homeVariable],
            RemoteFilePath.isAcceptable(home)
        else { return false }
        return configRoot == RemoteFilePath.join(home, ".claude")
    }

    private func claudeCodePID() async throws -> String? {
        let info = try await processInfo()
        if let pid = Self.claudeCodePID(in: info) { return pid }
        guard binder.isOnWindows, let group = info.foregroundProcessGroupID else { return nil }
        let launcher = String(group)
        if let launched, launched.launcher == launcher { return launched.pid }
        let facts = try await binder.processes(.init(pids: [launcher], readsStart: true, descendantsOf: launcher))
        launched = Self.claudeCodePID(startedBy: launcher, in: facts).map { Launched(launcher: launcher, pid: $0) }
        return launched?.pid
    }

    package static func claudeCodePID(
        startedBy launcher: String, in facts: [String: HostProcessReader.Facts]
    ) -> String? {
        HerdrCoreTerminalProcesses(facts: facts, root: launcher, scope: .wholeTree)
            .agentOnWindows(
                isAgent: HerdrCoreSessionBinder.isClaudeCode, runtimes: HerdrCoreSessionBinder.windowsRuntimes)
    }

    private static func claudeCodePID(in info: PaneProcessInfo) -> String? {
        let found = (info.foregroundProcesses ?? []).filter {
            HerdrCoreSessionBinder.isClaudeCode(.init(name: $0.name))
        }
        let leader = found.first { $0.pid == info.foregroundProcessGroupID }
        return (leader ?? (found.count == 1 ? found.first : nil)).map { String($0.pid) }
    }
}
