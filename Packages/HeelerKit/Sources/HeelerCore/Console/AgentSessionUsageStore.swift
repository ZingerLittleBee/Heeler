import Foundation
import Observation

/// Follows one Agent's session file for the terminal usage strip (#325).
///
/// The file reaches tens of megabytes and only ever grows, so this keeps the
/// bytes it has already folded and reads from there: a refresh fetches the
/// appended tail instead of the whole file again. Nothing is persisted — the
/// offset and the totals live here for as long as the screen does, which is
/// enough because a reconnect re-reads from zero once.
@MainActor
@Observable
package final class AgentSessionUsageStore {
    /// What the strip renders; empty until a billed entry has been folded.
    package private(set) var usage = AgentSessionUsage()
    /// Whether omp shows its own `tok/s` readout (`composer.tokenRate`), read
    /// from the config beside the session file. The strip shows the rate
    /// exactly when the Agent would.
    package private(set) var showsTokenRate = false
    /// The current model's context window as omp on the Host reports it,
    /// nil until asked or when omp does not know. Looked up once per model
    /// selector for the store's life; a model omp cannot size stays unsized
    /// rather than being asked about on every tick.
    package private(set) var contextWindow: Int?
    @ObservationIgnored private var contextWindows: [String: Int?] = [:]
    @ObservationIgnored private var resolvingSelector: String?

    package init() {}

    /// `11.0%` once the window is known, `30K` until then.
    package var contextText: String? { usage.contextText(window: contextWindow) }

    /// How long a config read stays good for. The setting is toggled by hand
    /// and rarely, so a minute of lag costs nothing; re-reading on every tick
    /// would double the strip's round trips.
    package static let configInterval: Duration = .seconds(60)
    /// omp's config is a few hundred bytes; a file this large is not it.
    package static let configBytes = 256 * 1_024

    /// How much one refresh may download. A screen opened mid-session catches
    /// up in a single pass for every realistic file, and a file larger than
    /// this finishes catching up over the following refreshes.
    package static let catchUpBytes = 16 * 1_024 * 1_024
    package static let chunkBytes = 512 * 1_024
    package static let weakChunkBytes = 64 * 1_024

    /// The file the offset below belongs to. Read activity never observes the
    /// store, so it is excluded from observation.
    @ObservationIgnored private var followedPath: String?
    @ObservationIgnored private var offset: UInt64 = 0
    @ObservationIgnored package private(set) var isCaughtUp = false
    @ObservationIgnored package private(set) var fileIsMissing = false
    /// Bytes after the last newline: a line is folded only once it is complete,
    /// so a refresh never parses half of a line another process is still
    /// writing.
    @ObservationIgnored private var pending = Data()
    /// Counts refreshes so one that resumes from a read after a newer refresh
    /// began can tell, and drop its bytes: `.task(id:)` cancels the previous
    /// follower on a path change but does not wait for it, and its read may
    /// still land after the new path's totals are in place.
    @ObservationIgnored private var refreshGeneration: UInt64 = 0
    @ObservationIgnored private var configReadAt: ContinuousClock.Instant?
    @ObservationIgnored private var configPath: String?

    package func refresh(
        path: String,
        read: (RemoteFileRange) async throws -> RemoteFileSlice,
        resolveContextWindow: ((String) async throws -> Int?)? = nil,
        chunkBytes: Int = AgentSessionUsageStore.chunkBytes
    ) async {
        refreshGeneration &+= 1
        let generation = refreshGeneration
        if path != followedPath {
            let nextConfigPath = AgentSessionConfig.configPath(forSessionFile: path)
            if nextConfigPath != nil, nextConfigPath == configPath {
                fileIsMissing = false
                restart()
            } else {
                clear()
            }
            followedPath = path
        }
        await refreshConfigIfDue(sessionPath: path, generation: generation, read: read)
        guard generation == refreshGeneration, !Task.isCancelled else { return }
        await follow(path: path, generation: generation, chunkBytes: max(1, chunkBytes), read: read)
        guard generation == refreshGeneration, !Task.isCancelled else { return }
        if let selector = usage.modelSelector, let known = contextWindows[selector] {
            contextWindow = known
            return
        }
        if let resolveContextWindow {
            await resolveContextWindowIfNeeded(generation: generation, resolve: resolveContextWindow)
        }
    }

    private func follow(
        path: String,
        generation: UInt64,
        chunkBytes: Int,
        read: (RemoteFileRange) async throws -> RemoteFileSlice
    ) async {
        var budget = Self.catchUpBytes
        while budget > 0 {
            let maxBytes = min(budget, chunkBytes)
            let slice: RemoteFileSlice
            do {
                slice = try await read(
                    RemoteFileRange(path: path, offset: offset, maxBytes: maxBytes))
            } catch {
                // A failed read says nothing about the file: keep the totals
                // and the offset, and try again on the next refresh.
                return
            }
            // A newer refresh owns the store now — another path, or the same
            // one re-followed. These bytes belong to the read that was current
            // when they were asked for, not to whatever is followed now.
            guard generation == refreshGeneration, !Task.isCancelled else { return }
            guard let length = slice.length else {
                // The session file is gone. Its figures were never Heeler's to
                // invent, so the strip goes back to showing nothing.
                clear()
                fileIsMissing = true
                isCaughtUp = true
                return
            }
            fileIsMissing = false
            if length < offset {
                // The path now holds a shorter file than the one the offset
                // addresses — replaced or rotated. Start over from its head,
                // still following it: dropping the path too would make the
                // next refresh start over a second time.
                restart()
                continue
            }
            if slice.data.isEmpty {
                isCaughtUp = true
                return
            }
            offset += UInt64(slice.data.count)
            budget -= slice.data.count
            pending.append(slice.data)
            await foldCompleteLines(generation: generation)
            guard generation == refreshGeneration, !Task.isCancelled else { return }
            if slice.data.count < maxBytes {
                isCaughtUp = true
                return
            }
            isCaughtUp = false
        }
    }

    package func clear() {
        followedPath = nil
        showsTokenRate = false
        configReadAt = nil
        configPath = nil
        fileIsMissing = false
        restart()
    }

    /// Asks the Host once per model. A failed lookup is not remembered, so
    /// the next refresh asks again; an answer of "unknown" is, so a model omp
    /// cannot size is not asked about every five seconds.
    private func resolveContextWindowIfNeeded(
        generation: UInt64,
        resolve: (String) async throws -> Int?
    ) async {
        guard let selector = usage.modelSelector else {
            contextWindow = nil
            return
        }
        if let known = contextWindows[selector] {
            contextWindow = known
            return
        }
        guard resolvingSelector != selector else { return }
        resolvingSelector = selector
        defer { resolvingSelector = nil }
        let window: Int?
        do {
            window = try await resolve(selector)
        } catch {
            return
        }
        guard generation == refreshGeneration, !Task.isCancelled else { return }
        contextWindows[selector] = window
        if usage.modelSelector == selector { contextWindow = window }
    }

    /// Reads omp's config once a minute. A failed read keeps the last answer;
    /// an absent config, or a session stored where no config sits beside it,
    /// means the readout is off.
    private func refreshConfigIfDue(
        sessionPath: String,
        generation: UInt64,
        read: (RemoteFileRange) async throws -> RemoteFileSlice
    ) async {
        if let configReadAt, ContinuousClock.now < configReadAt.advanced(by: Self.configInterval) {
            return
        }
        guard let configPath = AgentSessionConfig.configPath(forSessionFile: sessionPath) else {
            showsTokenRate = false
            self.configPath = nil
            configReadAt = .now
            return
        }
        let slice: RemoteFileSlice
        do {
            slice = try await read(
                RemoteFileRange(path: configPath, offset: 0, maxBytes: Self.configBytes))
        } catch {
            return
        }
        guard generation == refreshGeneration, !Task.isCancelled else { return }
        showsTokenRate = slice.length != nil && AgentSessionConfig.showsTokenRate(in: slice.data)
        self.configPath = configPath
        configReadAt = .now
    }

    /// Forgets what was read of the followed file, keeping the path.
    private func restart() {
        offset = 0
        isCaughtUp = false
        pending = Data()
        if usage != AgentSessionUsage() { usage = AgentSessionUsage() }
        if contextWindow != nil { contextWindow = nil }
    }

    private static let offActorFoldThreshold = 16 * 1_024

    nonisolated private static func foldChunk(_ chunk: Data, into initial: AgentSessionUsage) -> AgentSessionUsage {
        var folded = initial
        var cursor = chunk.startIndex
        while cursor < chunk.endIndex {
            let end = chunk[cursor...].firstIndex(of: 0x0A) ?? chunk.endIndex
            if end > cursor {
                folded.fold(line: Data(chunk[cursor..<end]))
            }
            cursor = end < chunk.endIndex ? chunk.index(after: end) : chunk.endIndex
        }
        return folded
    }

    private func foldCompleteLines(generation: UInt64) async {
        guard let lastNewline = pending.lastIndex(of: 0x0A) else { return }
        let completeEnd = pending.index(after: lastNewline)
        let chunk = Data(pending[pending.startIndex..<completeEnd])
        pending.removeSubrange(pending.startIndex..<completeEnd)
        let base = usage
        let updated: AgentSessionUsage
        if chunk.count >= Self.offActorFoldThreshold {
            updated = await Task.detached(priority: .utility) {
                Self.foldChunk(chunk, into: base)
            }.value
            guard generation == refreshGeneration, !Task.isCancelled else { return }
        } else {
            updated = Self.foldChunk(chunk, into: base)
        }
        if updated != usage {
            usage = updated
        }
    }
}
