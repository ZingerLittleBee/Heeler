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

    private let binder: HerdrCoreSessionBinder
    private let processInfo: @Sendable () async throws -> PaneProcessInfo
    private var process: Process?
    private var move: Move?
    private var configRoots: [String: String] = [:]

    package init(
        files: ChatHostFiles,
        processInfo: @escaping @Sendable () async throws -> PaneProcessInfo,
        processes: @escaping @Sendable (HostProcessReader.Request) async throws -> [String: HostProcessReader.Facts]
    ) {
        binder = HerdrCoreSessionBinder(program: .claude, processes: processes, files: files, clearLabels: { _ in })
        self.processInfo = processInfo
    }

    package func follow(_ record: Agent) async -> Agent {
        guard let reported = record.agentSession,
            case .bound(let reference) = ConversationReference.resolve(reported), reference.program == .claude
        else { return record }
        if let live = try? await liveSession() {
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

    private func liveSession() async throws -> (sessionID: String, configRoot: String, isDefaultFolder: Bool)? {
        guard let pid = Self.claudeCodePID(in: try await processInfo()) else { return nil }
        if let process, process.pid == pid, let found = try await entry(of: process) { return found }
        let facts = try await binder.processes(
            .init(pids: [pid], readsStart: true, valuesOf: binder.processAsk.values))
        guard let facts = facts[pid], case .value(let start) = facts.start,
            let configRoot = binder.transcriptRoot(of: facts)
        else { return nil }
        let read = Process(
            pid: pid, start: start, configRoot: configRoot,
            isDefaultFolder: Self.isDefaultFolder(configRoot, facts: facts))
        process = read
        return try await entry(of: read)
    }

    private func entry(of process: Process) async throws -> (sessionID: String, configRoot: String, isDefaultFolder: Bool)? {
        try await binder.readEntry(under: process.configRoot, pid: process.pid, start: process.start)
            .map { ($0.sessionID, process.configRoot, process.isDefaultFolder) }
    }

    private static func isDefaultFolder(_ configRoot: String, facts: HostProcessReader.Facts) -> Bool {
        guard case .value(let home)? = facts.variables[HerdrCoreSessionBinder.homeVariable],
            RemoteFilePath.isAcceptable(home)
        else { return false }
        return configRoot == RemoteFilePath.join(home, ".claude")
    }

    private static func claudeCodePID(in info: PaneProcessInfo) -> String? {
        let found = (info.foregroundProcesses ?? []).filter {
            HerdrCoreSessionBinder.isClaudeCode(.init(name: $0.name))
        }
        let leader = found.first { $0.pid == info.foregroundProcessGroupID }
        return (leader ?? (found.count == 1 ? found.first : nil)).map { String($0.pid) }
    }
}
