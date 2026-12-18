import Foundation
import HeelerExtensionCore
import HeelerCore
import HeelerChatCore

/// herdr can keep naming the conversation Claude Code has left, as after the
/// session is copied to another account (#1273). The process's own registry
/// entry names the one it is in (ADR 0034).
@MainActor
package final class HerdrTUIClaudeSession {
    private struct Process {
        let pid: String
        let start: String
        let configRoot: String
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

    /// herdr's record, naming the session the process is in where that differs.
    /// A read that says nothing leaves the last answer for the same report.
    package func follow(_ record: Agent) async -> Agent {
        guard let reported = record.agentSession,
            case .bound(let reference) = ConversationReference.resolve(reported), reference.program == .claude
        else { return record }
        if let live = try? await liveSession() {
            if ConversationReference(program: .claude, sessionID: live.sessionID).namesSameSession(as: reference) {
                move = nil
            } else {
                move = Move(
                    reported: reference,
                    session: AgentSessionInfo(
                        agent: reported.agent, kind: .id, source: reported.source, value: live.sessionID))
                configRoots[live.sessionID] = live.configRoot
            }
        } else if move?.reported != reference {
            move = nil
        }
        return move.map { record.applyingAgentSession($0.session) } ?? record
    }

    /// The config folder of a session `follow` moved to, which can be one no
    /// added Account names.
    package func configRoot(for reference: ConversationReference) -> String? {
        configRoots[reference.sessionID]
    }

    private func liveSession() async throws -> (sessionID: String, configRoot: String)? {
        guard let pid = Self.claudeCodePID(in: try await processInfo()) else { return nil }
        if let process, process.pid == pid, let found = try await entry(of: process) { return found }
        let facts = try await binder.processes(
            .init(pids: [pid], readsStart: true, valuesOf: binder.processAsk.values))
        guard let facts = facts[pid], case .value(let start) = facts.start,
            let configRoot = binder.transcriptRoot(of: facts)
        else { return nil }
        let read = Process(pid: pid, start: start, configRoot: configRoot)
        process = read
        return try await entry(of: read)
    }

    private func entry(of process: Process) async throws -> (sessionID: String, configRoot: String)? {
        try await binder.readEntry(under: process.configRoot, pid: process.pid, start: process.start)
            .map { ($0.sessionID, process.configRoot) }
    }

    /// The foreground job's leader when it is Claude Code, else the only Claude
    /// Code in the job.
    private static func claudeCodePID(in info: PaneProcessInfo) -> String? {
        let found = (info.foregroundProcesses ?? []).filter {
            HerdrCoreSessionBinder.isClaudeCode(.init(name: $0.name))
        }
        let leader = found.first { $0.pid == info.foregroundProcessGroupID }
        return (leader ?? (found.count == 1 ? found.first : nil)).map { String($0.pid) }
    }
}
