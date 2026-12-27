import Foundation
import HeelerCore

/// One rollout file of a Codex thread.
package struct CodexRolloutSegment: Hashable, Sendable {
    package let path: String
    package let name: CodexRolloutFileName

    package init(path: String, name: CodexRolloutFileName) {
        self.path = path
        self.name = name
    }
}

/// Where a Codex thread's rollout files live on the Host.
package struct CodexTranscriptLocation: Hashable, Sendable {
    package let segments: [CodexRolloutSegment]
    package let root: String

    package var live: CodexRolloutSegment? { segments.last }

    package init(segments: [CodexRolloutSegment], root: String = "") {
        self.segments = segments
        self.root = root
    }
}

package enum CodexTranscriptUnavailable: Error, Hashable, Sendable {
    /// No searched directory holds the thread's rollout. Codex writes the
    /// file only after the first prompt.
    case notFound
    /// The newest segment is compressed (`.jsonl.zst`).
    case compressed
    /// The newest file's `session_meta` names a different thread.
    case mismatched
}

/// Finds a Codex thread's rollout under `~/.codex`, then under each added
/// Account's Codex home.
///
/// Rollouts live in `sessions/YYYY/MM/DD/` by the Host's local date when the
/// thread started, which the version 7 UUID's timestamp gives to within a
/// day of time zone. A revert writes its new segment under the date it
/// happened, so today's neighbourhood is searched too; archiving moves files
/// unchanged into the flat `archived_sessions/`. Directory listings are
/// filtered on the Host by the thread id, so a busy day costs only matches.
///
/// `configRoot` is the Agent's own `CODEX_HOME` on herdr-core (ADR 0034). Without
/// one it looks under `~/.codex`, then each added Account's home.
package struct CodexTranscriptLocator: Sendable {
    package let files: ChatHostFiles
    package let now: @Sendable () -> Date

    package init(files: ChatHostFiles, now: @escaping @Sendable () -> Date = { Date() }) {
        self.files = files
        self.now = now
    }

    package func locate(
        threadID: String, configRoot: String? = nil
    ) async throws -> Result<CodexTranscriptLocation, CodexTranscriptUnavailable> {
        // A thread lives under one Codex home: the Agent's own when its process
        // names one, else the default's or an added Account's (`CODEX_HOME`).
        let roots: [String]
        if let configRoot {
            roots = [configRoot]
        } else {
            let home = try await files.home()
            roots = try await files.configRoots(for: .codex, defaultRoot: RemoteFilePath.join(home, ".codex"))
        }
        let now = now()
        return try await ChatHostFiles.firstAnswer(across: roots) {
            root -> Result<CodexTranscriptLocation, CodexTranscriptUnavailable>? in
            var segments: [CodexRolloutSegment] = []
            for date in Self.dateDirectories(threadID: threadID, now: now) {
                segments += try await matches(
                    in: RemoteFilePath.join(root, "sessions", date), threadID: threadID)
            }
            if segments.isEmpty {
                segments = try await matches(
                    in: RemoteFilePath.join(root, "archived_sessions"), threadID: threadID)
            }
            let ordered = Set(segments).sorted { CodexRolloutFileName.isOrderedBefore($0.name, $1.name) }
            guard let newest = ordered.last else { return nil }
            guard !newest.name.isCompressed else { return .failure(.compressed) }
            // A listed file may still refuse reads; keep that refusal inside the Account search.
            guard try await sessionMetaNames(threadID, in: newest.path) else {
                return .failure(.mismatched)
            }
            // A plain copy shadows a compressed one of the same segment.
            let readable = ordered.filter { segment in
                !segment.name.isCompressed
            }
            return .success(CodexTranscriptLocation(segments: readable, root: root))
        } ?? .failure(.notFound)
    }

    package func path(ofRollout rolloutID: String, root: String) async throws -> String? {
        let folders =
            Self.dateDirectories(threadID: rolloutID, now: now()).map { RemoteFilePath.join(root, "sessions", $0) }
            + [RemoteFilePath.join(root, "archived_sessions")]
        for folder in folders {
            let listing = try await files.list(
                RemoteFileListingRequest(
                    directory: folder, kinds: [.regular, .symlink], namePrefix: "rollout-",
                    nameSuffixes: [".jsonl"], nameContains: rolloutID, maximumEntries: 200))
            let match = listing?.entries.first { CodexRolloutFileName(fileName: $0.name)?.rolloutID == rolloutID }
            if let match { return RemoteFilePath.join(folder, match.name) }
        }
        return nil
    }

    private func matches(in directory: String, threadID: String) async throws -> [CodexRolloutSegment] {
        let listing = try await files.list(
            RemoteFileListingRequest(
                directory: directory, kinds: [.regular, .symlink], namePrefix: "rollout-",
                nameSuffixes: [".jsonl", ".jsonl.zst"], nameContains: threadID,
                maximumEntries: 200))
        return (listing?.entries ?? []).compactMap { entry in
            guard let name = CodexRolloutFileName(fileName: entry.name), name.threadID == threadID
            else { return nil }
            return CodexRolloutSegment(path: RemoteFilePath.join(directory, entry.name), name: name)
        }
    }

    /// `YYYY/MM/DD` for the day before, of and after the thread's creation
    /// and today, in UTC: a Host's local date is within a day of it.
    package static func dateDirectories(threadID: String, now: Date) -> [String] {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC") ?? .gmt
        var days: [String] = []
        for anchor in [CodexThreadID.creationDate(of: threadID), now].compactMap(\.self) {
            for offset in -1...1 {
                guard let day = calendar.date(byAdding: .day, value: offset, to: anchor) else {
                    continue
                }
                let parts = calendar.dateComponents([.year, .month, .day], from: day)
                guard let year = parts.year, let month = parts.month, let dayOfMonth = parts.day
                else { continue }
                let text = "\(padded(year, 4))/\(padded(month, 2))/\(padded(dayOfMonth, 2))"
                if !days.contains(text) { days.append(text) }
            }
        }
        return days
    }

    package static func root(ofRolloutPath path: String) -> String? {
        let parts = path.split(separator: "/", omittingEmptySubsequences: false)
        if parts.count >= 6, parts[parts.count - 5] == "sessions" {
            let root = parts.dropLast(5).joined(separator: "/")
            return root.isEmpty ? nil : root
        }
        if parts.count >= 3, parts[parts.count - 2] == "archived_sessions" {
            let root = parts.dropLast(2).joined(separator: "/")
            return root.isEmpty ? nil : root
        }
        return nil
    }

    private static func padded(_ value: Int, _ width: Int) -> String {
        let digits = String(value)
        return String(repeating: "0", count: max(0, width - digits.count)) + digits
    }

    /// Line 1 of a rollout is its `session_meta`, whose `payload.id` is the
    /// thread id across reverts. The line carries the base instructions, so
    /// it can run to tens of kilobytes; a line longer than 1 MiB is accepted
    /// on its file name. A pre-envelope line (Codex 0.30 and older) names
    /// its session in a top-level `id`; it is accepted so that Chat can say
    /// the format is too old rather than that it is another conversation.
    private func sessionMetaNames(_ threadID: String, in path: String) async throws -> Bool {
        switch try await files.firstLine(of: path, initialBytes: 64 << 10, limit: 1 << 20) {
        case .line(let data):
            guard let line = try? JSONDecoder().decode(CodexFirstLine.self, from: data) else { return false }
            return line.threadID?.lowercased() == threadID
        case .unterminated, .tooLong:
            return true
        case nil:
            return false
        }
    }
}

package struct CodexListedRollout: Hashable, Sendable {
    package let segment: CodexRolloutSegment
    package let modified: UInt32?
}

package extension CodexTranscriptLocator {
    static func dayFolder(in root: String, daysBefore back: Int, _ now: Date) -> String? {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC") ?? .gmt
        guard let day = calendar.date(byAdding: .day, value: -back, to: now) else { return nil }
        let parts = calendar.dateComponents([.year, .month, .day], from: day)
        guard let year = parts.year, let month = parts.month, let date = parts.day else { return nil }
        return RemoteFilePath.join(root, "sessions", padded(year, 4), padded(month, 2), padded(date, 2))
    }

    static func rollouts(in folder: String, files: ChatHostFiles) async throws -> [CodexListedRollout] {
        let listing = try await files.list(
            RemoteFileListingRequest(
                directory: folder, kinds: [.regular], namePrefix: "rollout-", nameSuffixes: [".jsonl"]))
        return (listing?.entries ?? []).sorted { $0.name > $1.name }.compactMap { entry in
            guard let name = CodexRolloutFileName(fileName: entry.name) else { return nil }
            return CodexListedRollout(
                segment: CodexRolloutSegment(path: RemoteFilePath.join(folder, entry.name), name: name),
                modified: entry.status.modificationTime)
        }
    }
}

package struct CodexRolloutHead: Equatable, Sendable {
    /// `session_meta`, line 1, carries the base instructions, which reach tens of
    /// kilobytes.
    package static let byteLimit = 256 * 1024

    package let threadID: String
    package let isRoot: Bool
    package let cwd: String?

    package var directory: String? { cwd.flatMap { $0.hasPrefix("/") ? $0 : nil } }

    /// Line 1, when it is one `session_meta` naming the thread the file is named
    /// for. A head cut short or unreadable says nothing about whether this is the
    /// root, so the caller binds nothing.
    package static func read(
        _ rollout: CodexRolloutSegment, files: ChatHostFiles, initialBytes: Int = byteLimit
    ) async throws -> Self? {
        var slice = try await files.read(
            RemoteFileRange(path: rollout.path, offset: 0, maxBytes: min(initialBytes, byteLimit)))
        guard let length = slice.length else { return nil }
        if slice.data.firstIndex(of: UInt8(ascii: "\n")) == nil, slice.data.count < byteLimit,
            UInt64(slice.data.count) < length
        {
            slice = try await files.read(RemoteFileRange(path: rollout.path, offset: 0, maxBytes: byteLimit))
        }
        guard slice.length != nil, let newline = slice.data.firstIndex(of: UInt8(ascii: "\n")) else { return nil }
        return decode(firstLine: slice.data[slice.data.startIndex..<newline], of: rollout.name)
    }

    package static func decode(firstLine: Data, of name: CodexRolloutFileName) -> Self? {
        guard let line = try? JSONDecoder().decode(SessionMeta.self, from: firstLine),
            line.type == "session_meta", let threadID = ConversationReference.canonicalUUID(line.payload.id),
            threadID == ConversationReference.canonicalUUID(name.threadID)
        else { return nil }
        let payload = line.payload
        let isRoot = payload.parentThreadID == nil && payload.threadSource != "subagent" && payload.sourceIsPlain
        return Self(threadID: threadID, isRoot: isRoot, cwd: payload.cwd)
    }

    /// `source` is a word for a root (`cli`, `vscode`) and an object naming the
    /// parent for a subagent (Codex CLI 0.165.0, `host-evidence/codex`).
    private struct SessionMeta: Decodable {
        struct Payload: Decodable {
            let id: String
            let parentThreadID: String?
            let threadSource: String?
            let sourceIsPlain: Bool
            let cwd: String?

            private enum CodingKeys: String, CodingKey {
                case id, cwd, source
                case parentThreadID = "parent_thread_id"
                case threadSource = "thread_source"
            }

            init(from decoder: any Decoder) throws {
                let container = try decoder.container(keyedBy: CodingKeys.self)
                id = try container.decode(String.self, forKey: .id)
                parentThreadID = try? container.decodeIfPresent(String.self, forKey: .parentThreadID)
                threadSource = try? container.decodeIfPresent(String.self, forKey: .threadSource)
                cwd = try? container.decodeIfPresent(String.self, forKey: .cwd)
                sourceIsPlain =
                    !container.contains(.source) || (try? container.decode(String.self, forKey: .source)) != nil
            }
        }

        let type: String
        let payload: Payload
    }
}
