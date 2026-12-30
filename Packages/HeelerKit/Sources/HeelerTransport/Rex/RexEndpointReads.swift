import Foundation
import HeelerChatCore
import HeelerCore
import HeelerSSH

package actor RexEndpointReads: RexHostReads {
    private static let retryDelay: Duration = .seconds(30)

    private let open: @Sendable () async throws -> any WindowsTerminalExecChannel
    private nonisolated let processReadCache = HostProcessReadCache()
    private var batch: HostReadBatch?
    private var channel: (any WindowsTerminalExecChannel)?
    private var openingFailure: (any Error)?
    private var retryAt: ContinuousClock.Instant?
    private var home: String?
    private var isClosed = false

    package init(open: @escaping @Sendable () async throws -> any WindowsTerminalExecChannel) {
        self.open = open
    }

    package func close() async {
        isClosed = true
        try? await channel?.close(timeout: .seconds(2))
        channel = nil
        await batch?.close()
        batch = nil
    }

    package func readFileSlice(_ range: RemoteFileRange) async throws -> RemoteFileSlice {
        guard range.containingDirectory == nil else { throw Self.unavailable }
        return try await readHostFileRange(range)
    }

    package func readHostFileRange(_ range: RemoteFileRange) async throws -> RemoteFileSlice {
        try Self.require(range.path)
        return try await ask { try await $0.read(range) }
    }

    package func readHostFileHeadAndTailResult(
        path: String, headBytes: Int, tailBytes: Int, expectedSize: UInt64?
    ) async throws -> RemoteFileHeadAndTailResult {
        guard let status = try await fileStatus(atPath: path) else { return .missing }
        var head = Data()
        if headBytes > 0 {
            head = try await readHostFileRange(RemoteFileRange(path: path, offset: 0, maxBytes: headBytes)).data
        }
        var tail = Data()
        if tailBytes > 0, let size = status.size, expectedSize == nil || expectedSize == size {
            let wanted = min(UInt64(tailBytes), size)
            if size <= UInt64(head.count) {
                tail = Data(head.prefix(Int(size)).suffix(Int(wanted)))
            } else if wanted > 0 {
                tail = try await readHostFileRange(
                    RemoteFileRange(path: path, offset: size - wanted, maxBytes: Int(wanted))
                ).data
            }
        }
        return .found(RemoteFileHeadAndTail(status: status, head: head, tail: tail))
    }

    package func fileStatus(atPath path: String) async throws -> RemoteFileStatus? {
        try Self.require(path)
        return try await ask { try await $0.status(path) }
    }

    package func listFiles(_ request: RemoteFileListingRequest) async throws -> RemoteFileListing? {
        try Self.require(request.directory)
        let query = SSHSFTPEntryQuery(request)
        return try await ask { try await $0.list(request.directory, matching: query) }
    }

    package func hostHomeDirectory() async throws -> String {
        if let home { return home }
        let result = try await run(Data(#"printf %s "$HOME""#.utf8), slot: "home", seconds: 8)
        guard result.exitStatus == 0, let found = String(data: result.stdout, encoding: .utf8),
            RemoteFilePath.isAcceptable(found)
        else { throw Self.unavailable }
        home = found
        return found
    }

    package func readProcesses(
        _ request: HostProcessReader.Request
    ) async throws -> [String: HostProcessReader.Facts] {
        try await processReadCache.read(request) {
            let nonce = HostProcessReader.makeNonce()
            let result = try await self.run(
                HostProcessReader.script(request, nonce: nonce), slot: "processes", seconds: 8)
            guard result.exitStatus == 0 else { return [:] }
            return try HostProcessReader.parse(stdout: result.stdout, nonce: nonce, request: request)
        }
    }

    package func scanConversations(
        _ request: HostConversationScan.Request
    ) async throws -> HostConversationScan.Listing {
        let result = try await run(
            HostConversationScan.script(request), slot: "conversations", seconds: HostConversationScan.remoteSeconds)
        guard result.exitStatus == 0 else {
            throw TransportError.hostFeatureUnavailable(feature: String(localized: "Resume Conversation"))
        }
        return try HostConversationScan.parse(stdout: result.stdout, request: request)
    }

    package func skimTranscript(_ request: HostTranscriptSkim.Request) async throws -> HostTranscriptSkim.Page {
        let result = try await run(
            HostTranscriptSkim.script(request), slot: "skim", seconds: HostTranscriptSkim.remoteSeconds)
        guard result.exitStatus != HostTranscriptSkim.unavailableStatus else { throw Self.unavailable }
        guard result.exitStatus == 0 else { throw HostTranscriptSkim.Failure.unusable }
        return try HostTranscriptSkim.parse(stdout: result.stdout, request: request)
    }

    package func scanSwarm(_ request: HostSwarmScan.Request) async throws -> HostSwarmScan.Page {
        let result = try await run(HostSwarmScan.script(request), slot: "swarm", seconds: HostSwarmScan.remoteSeconds)
        guard result.exitStatus != HostSwarmScan.unavailableStatus else { throw Self.unavailable }
        guard result.exitStatus == 0 else { throw HostSwarmScan.Failure.unusable }
        return try HostSwarmScan.parse(stdout: result.stdout, request: request)
    }

    private func run(_ script: Data, slot: String, seconds: Int64) async throws -> GitExecResult {
        do {
            return try await ask { try await $0.run(script, slot: slot, seconds: seconds) }
        } catch TransportError.hostFileUnreadable {
            throw TransportError.hostFileTimedOut
        }
    }

    private func ask<Answer: Sendable>(
        _ read: @Sendable (HostReadBatch) async throws -> Answer?
    ) async throws -> Answer {
        for _ in 0..<2 {
            let batch = try await openBatch()
            do {
                if let answer = try await read(batch) { return answer }
            } catch is CancellationError {
                throw TransportError.cancelled
            }
            if await batch.isReady() { throw TransportError.hostFileUnreadable(status: 3) }
        }
        throw TransportError.hostFileTimedOut
    }

    private func openBatch() async throws -> HostReadBatch {
        if let batch {
            if await batch.isReady() { return batch }
            if self.batch === batch { self.batch = nil }
        }
        guard !isClosed else {
            throw TransportError.sshUnreachable(detail: String(localized: "The Host is not connected."))
        }
        if let retryAt, retryAt > .now { throw openingFailure ?? Self.unavailable }
        let current = batch ?? HostReadBatch(opensAtOnce: true)
        batch = current
        if await current.serves(ObjectIdentifier(self), connect: { try await self.connect() }) {
            retryAt = nil
            return current
        }
        if batch === current {
            batch = nil
            retryAt = .now + Self.retryDelay
        }
        throw openingFailure ?? Self.unavailable
    }

    private func connect() async throws -> any WindowsTerminalExecChannel {
        openingFailure = nil
        do {
            let opened = try await open()
            channel = opened
            return opened
        } catch let error as RexControlError {
            openingFailure = TransportError(rexControl: error)
            throw error
        } catch {
            openingFailure = error as? TransportError ?? TransportError.hostFileTimedOut
            throw error
        }
    }

    private static var unavailable: TransportError {
        .hostFeatureUnavailable(feature: String(localized: "Chat"))
    }

    private static func require(_ path: String) throws {
        guard RemoteFilePath.isAcceptable(path) else { throw TransportError.invalidDirectoryPath(path: path) }
    }
}
