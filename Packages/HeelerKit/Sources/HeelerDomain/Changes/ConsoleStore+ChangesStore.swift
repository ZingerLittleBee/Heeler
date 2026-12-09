import Foundation
import HeelerCore

extension ConsoleStore {
    package func makeChangesStore(
        agentID: ConsoleAgent.ID,
        hostID: Host.ID,
        fixedDirectory: String? = nil,
        openingDirectory: String?
    ) -> ChangesStore {
        ChangesStore(
            directory: { [weak self] in
                fixedDirectory ?? self?.agents.first { $0.id == agentID }?.directory
                    ?? openingDirectory
            },
            read: { [weak self] request in
                guard let self else { throw TransportError.cancelled }
                await self.yieldToForegroundChatLoad(on: hostID)
                try Task.checkCancellation()
                return try await self.readChanges(request, on: hostID)
            },
            readPatch: { [weak self] request in
                guard let self else { throw TransportError.cancelled }
                return try await self.readFilePatch(request, on: hostID)
            },
            listUntrackedDirectory: { [weak self] request in
                guard let self else { throw TransportError.cancelled }
                return try await self.listUntrackedDirectory(request, on: hostID)
            },
            readCommitLog: { [weak self] request in
                guard let self else { throw TransportError.cancelled }
                return try await self.readCommitLog(request, on: hostID)
            },
            readCommit: { [weak self] request in
                guard let self else { throw TransportError.cancelled }
                return try await self.readCommit(request, on: hostID)
            },
            gate: gitExecGate(for: hostID),
            agentStatus: { [weak self] in
                self?.agentStatusUpdates(for: agentID) ?? AsyncStream { $0.finish() }
            })
    }
}
