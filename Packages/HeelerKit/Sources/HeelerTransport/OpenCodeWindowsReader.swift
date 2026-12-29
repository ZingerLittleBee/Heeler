import Foundation
import HeelerSSH
import HeelerCore

package actor OpenCodeWindowsReader {
    private static let closeTimeout = Duration.seconds(2)
    private static let readChunkBytes = 64 * 1024
    private static let maximumAnswerBytes = OpenCodeProbe.outputCap + 256 * 1024

    private let idleTimeout: Duration
    private let openExec: @Sendable () async throws -> any WindowsTerminalExecChannel
    private var channel: (any WindowsTerminalExecChannel)?
    private var isAnswering = false
    private var idleRelease: Task<Void, Never>?

    package init(
        idleTimeout: Duration, openExec: @escaping @Sendable () async throws -> any WindowsTerminalExecChannel
    ) {
        self.idleTimeout = idleTimeout
        self.openExec = openExec
    }

    package var isOpen: Bool { channel != nil }

    package func open() async throws {
        guard channel == nil else { return }
        channel = try await openExec()
        scheduleIdleRelease()
    }

    package func answer(_ query: OpenCodeQuery, timeout: Duration) async throws -> OpenCodeQueryResponse {
        let nonce = OpenCodeProbe.makeNonce()
        let answer = try await answer(
            OpenCodeProbe.windowsRequest(query, nonce: nonce), nonce: nonce, timeout: timeout)
        return try OpenCodeProbe.parseWindows(
            answer.output, exitStatus: answer.exitStatus, nonce: nonce, query: query)
    }

    package func answer(_ query: GrokStoreQuery, timeout: Duration) async throws -> GrokStoreQueryResponse {
        let nonce = OpenCodeProbe.makeNonce()
        let answer = try await answer(
            GrokStoreProbe.windowsRequest(query, nonce: nonce), nonce: nonce, timeout: timeout)
        return try GrokStoreProbe.parseWindows(
            answer.output, exitStatus: answer.exitStatus, nonce: nonce, query: query)
    }

    private func answer(
        _ request: Data, nonce: String, timeout: Duration
    ) async throws -> (output: Data, exitStatus: Int32) {
        isAnswering = true
        defer {
            isAnswering = false
            scheduleIdleRelease()
        }
        do {
            return try await exchange(
                request, until: OpenCodeProbe.windowsAnswerEnd(nonce: nonce),
                deadline: ContinuousClock.now.advanced(by: timeout))
        } catch {
            await release()
            throw error
        }
    }

    package func releaseIfIdle() async {
        guard !isAnswering else { return }
        await release()
    }

    private func exchange(
        _ request: Data, until end: Data, deadline: ContinuousClock.Instant
    ) async throws -> (output: Data, exitStatus: Int32) {
        try await open()
        guard let channel else { throw SSHError.channelFailed }
        try await channel.write(request, timeout: ContinuousClock.now.duration(to: deadline))
        var output = Data()
        while output.suffix(end.count) != end {
            let remaining = ContinuousClock.now.duration(to: deadline)
            guard remaining > .zero else { throw SSHError.timedOut }
            guard output.count < Self.maximumAnswerBytes else { throw SSHError.channelFailed }
            guard let bytes = try await channel.read(maximumBytes: Self.readChunkBytes, timeout: remaining) else {
                let exitStatus = try await channel.exitStatus(timeout: Self.closeTimeout)
                await release()
                return (output, exitStatus)
            }
            output.append(bytes)
        }
        return (output, 0)
    }

    private func release() async {
        idleRelease?.cancel()
        idleRelease = nil
        guard let channel else { return }
        self.channel = nil
        try? await channel.close(timeout: Self.closeTimeout)
    }

    private func scheduleIdleRelease() {
        idleRelease?.cancel()
        idleRelease = nil
        guard channel != nil else { return }
        idleRelease = Task { [weak self, idleTimeout] in
            try? await Task.sleep(for: idleTimeout)
            guard !Task.isCancelled else { return }
            await self?.releaseIfIdle()
        }
    }
}
