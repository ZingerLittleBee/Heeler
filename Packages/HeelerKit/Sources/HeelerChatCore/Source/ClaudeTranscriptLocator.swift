import Foundation
import HeelerCore

/// Where a Claude Code session's transcript lives on the Host.
package struct ClaudeTranscriptLocation: Hashable, Sendable {
    package let transcriptPath: String

    /// `<session>/subagents/` beside the transcript at `transcriptPath`,
    /// where its Subagents and teammates keep their own transcripts.
    package static func subagentsDirectory(transcriptPath: String) -> String? {
        guard transcriptPath.hasSuffix(".jsonl") else { return nil }
        let path = RemoteFilePath.join(String(transcriptPath.dropLast(".jsonl".count)), "subagents")
        return RemoteFilePath.isAcceptable(path) ? path : nil
    }

    package static func taskOutputDirectory(
        temporaryDirectory: String, transcriptPath: String, projectFolder: (String) -> String = { $0 }
    ) -> String? {
        guard transcriptPath.hasSuffix(".jsonl") else { return nil }
        let components = transcriptPath.split(separator: "/")
        guard components.count >= 2 else { return nil }
        let session = String(components[components.count - 1].dropLast(".jsonl".count))
        let project = String(components[components.count - 2])
        guard !session.isEmpty else { return nil }
        let path = RemoteFilePath.join(temporaryDirectory, projectFolder(project), session, "tasks")
        return RemoteFilePath.isAcceptable(path) ? path : nil
    }

    /// Where a Workflow run records its agents:
    /// `<session>/subagents/workflows/<runId>/journal.jsonl` beside the
    /// transcript at `transcriptPath`. Only the run id comes from the
    /// transcript, so it must stay one path component.
    package static func workflowJournalPath(transcriptPath: String, runID: String) -> String? {
        guard transcriptPath.hasSuffix(".jsonl"), isWorkflowRunID(runID) else { return nil }
        let session = String(transcriptPath.dropLast(".jsonl".count))
        let path = RemoteFilePath.join(session, "subagents", "workflows", runID, "journal.jsonl")
        return RemoteFilePath.isAcceptable(path) ? path : nil
    }

    /// Where Claude Code writes a Workflow's per-agent state once the run
    /// ends (`<session>/workflows/<runId>.json`), derived from its validated
    /// `journalPath`.
    package static func workflowRunFile(forJournalPath journalPath: String) -> String? {
        let suffix = "/journal.jsonl"
        let middle = "/subagents/workflows/"
        guard journalPath.hasSuffix(suffix),
            let range = journalPath.range(of: middle, options: .backwards)
        else { return nil }
        let session = String(journalPath[..<range.lowerBound])
        let runEnd = journalPath.index(journalPath.endIndex, offsetBy: -suffix.count)
        let runID = String(journalPath[range.upperBound..<runEnd])
        guard !session.isEmpty, isWorkflowRunID(runID) else { return nil }
        let path = RemoteFilePath.join(session, "workflows", "\(runID).json")
        return RemoteFilePath.isAcceptable(path) ? path : nil
    }

    /// `wf_` and up to 61 ASCII letters, digits or hyphens. Claude Code
    /// writes twelve (`wf_2d6c7df2-dc3`); a longer id still reads.
    package static func isWorkflowRunID(_ id: String) -> Bool {
        guard id.hasPrefix("wf_") else { return false }
        let rest = id.utf8.dropFirst(3)
        return (1...61).contains(rest.count)
            && rest.allSatisfy { byte in
                (UInt8(ascii: "0")...UInt8(ascii: "9")).contains(byte)
                    || (UInt8(ascii: "A")...UInt8(ascii: "Z")).contains(byte)
                    || (UInt8(ascii: "a")...UInt8(ascii: "z")).contains(byte) || byte == UInt8(ascii: "-")
            }
    }

    /// Agent ids are short hex strings; anything that could leave the
    /// directory is refused.
    package static func isSafeComponent(_ text: String) -> Bool {
        !text.isEmpty && text.utf8.count <= 128
            && text.unicodeScalars.allSatisfy {
                CharacterSet.alphanumerics.contains($0) || $0 == "-" || $0 == "_"
            }
    }
}

package enum ClaudeTranscriptUnavailable: Error, Hashable, Sendable {
    /// No searched directory holds the session's file. `searchedAll` is false
    /// when a listing was cut short, the stat budget ran out, or the search
    /// kept to the Agent's directories, so the file may still exist.
    case notFound(searchedAll: Bool)
    /// No searched directory holds the file, but Claude started the session
    /// under this home: it writes the file with the first message.
    case notWritten
    /// A file with the session's name holds a different session or a
    /// subagent's transcript.
    case mismatched
}

/// Finds a Claude Code session transcript under `~/.claude/projects`, then
/// under each added Account's `projects` (#621).
///
/// Claude files a session under the key of the directory it started in, so
/// the Agent's current and launch directories are tried first, both
/// NFC-normalized and as reported. A key over 200 characters ends in a hash
/// the CLI may compute differently, so directories sharing its prefix are
/// listed. Last, every project directory is tried, closest name first,
/// within a stat budget: `/cd` moves a session to another directory.
///
/// A session with no file anywhere may be new: Claude Code makes
/// `session-env/<id>` when it starts a session, before running the
/// SessionStart hooks that report it to herdr, keeps it after the session
/// ends, and writes the transcript only with the first message (2.1.312).
package struct ClaudeTranscriptLocator: Sendable {
    package let files: ChatHostFiles
    package var statBudget = 200
    package var projectListingLimit = 1_000
    package var ownDirectoryRecheckInterval = 20

    package init(files: ChatHostFiles) {
        self.files = files
    }

    /// `searchesEveryProject` false keeps to the Agent's directories, a
    /// few stats, for a new session whose file comes under one of them.
    ///
    /// `configRoot` is the Agent's own config dir when a check of its process
    /// found the session there (ADR 0034). A session it found is running, so
    /// with no file it is one still to write. Nil looks under `~/.claude`,
    /// then each added Account's directory.
    package func locate(
        sessionID: String, directories: [String], searchesEveryProject: Bool = true, configRoot: String? = nil
    ) async throws -> Result<ClaudeTranscriptLocation, ClaudeTranscriptUnavailable> {
        let configs: [String]
        if let configRoot {
            configs = [configRoot]
        } else {
            let home = try await files.home()
            configs = try await files.configRoots(
                for: .claude, defaultRoot: RemoteFilePath.join(home, ".claude"))
        }
        let fileName = "\(sessionID).jsonl"
        let plan = Self.plan(directories: directories)
        var tried = Set<String>()
        var stats = 0
        var sawMismatch = false

        func attempt(_ projects: String, _ key: String, again: Bool = false) async throws
            -> ClaudeTranscriptLocation?
        {
            let directory = RemoteFilePath.join(projects, key)
            guard tried.insert(directory).inserted || again else { return nil }
            let path = RemoteFilePath.join(directory, fileName)
            if !again { stats += 1 }
            guard let status = try await files.status(path), Self.isUsable(status) else { return nil }
            switch try await verify(path: path, sessionID: sessionID) {
            case true:
                return ClaudeTranscriptLocation(transcriptPath: path)
            case false:
                sawMismatch = true
                return nil
            }
        }

        // A config root the Host will not let Heeler read is skipped, so a
        // later Account can still hold the session; the refusal is thrown
        // when no root does.
        var refusal: (any Error)?
        var refused: Set<String> = []
        func skippingRefusal<Value>(_ config: String, _ work: () async throws -> Value?) async throws -> Value? {
            guard !refused.contains(config) else { return nil }
            do {
                return try await work()
            } catch TransportError.hostFileUnreadable(let status) {
                refused.insert(config)
                refusal = refusal ?? TransportError.hostFileUnreadable(status: status)
                return nil
            }
        }

        // The Agent's own directories under every config root first, the
        // Default Account's before the added ones'.
        for config in configs {
            let projects = RemoteFilePath.join(config, "projects")
            let found = try await skippingRefusal(config) { () -> ClaudeTranscriptLocation? in
                for key in plan.exactKeys {
                    if let found = try await attempt(projects, key) { return found }
                }
                for prefix in plan.longKeyPrefixes {
                    let listing = try await files.list(
                        RemoteFileListingRequest(
                            directory: projects, kinds: [.directory, .symlink], namePrefix: prefix,
                            maximumEntries: 100))
                    for entry in listing?.entries ?? [] {
                        if let found = try await attempt(projects, entry.name) { return found }
                    }
                }
                return nil
            }
            if let found { return .success(found) }
        }
        guard searchesEveryProject else {
            if sawMismatch { return .failure(.mismatched) }
            if let refusal { throw refusal }
            return .failure(.notFound(searchedAll: false))
        }
        func missing(searchedAll: Bool) async throws -> ClaudeTranscriptUnavailable {
            if sawMismatch { return .mismatched }
            // A session the Agent's process named is running: with no file, it
            // is one still to write.
            if configRoot != nil, refusal == nil { return .notWritten }
            for config in configs where !refused.contains(config) {
                if try await sessionStarted(config: config, sessionID: sessionID) { return .notWritten }
            }
            if let refusal { throw refusal }
            return .notFound(searchedAll: searchedAll)
        }
        func ownKeysAgain() async throws -> ClaudeTranscriptLocation? {
            for config in configs {
                let projects = RemoteFilePath.join(config, "projects")
                let found = try await skippingRefusal(config) { () -> ClaudeTranscriptLocation? in
                    for key in plan.exactKeys {
                        if let found = try await attempt(projects, key, again: true) { return found }
                    }
                    return nil
                }
                if let found { return found }
            }
            return nil
        }
        var searchedAll = true
        var budgetSpent = false
        var scanned = 0
        for config in configs where !budgetSpent {
            let projects = RemoteFilePath.join(config, "projects")
            let found = try await skippingRefusal(config) { () -> ClaudeTranscriptLocation? in
                guard
                    let listing = try await files.list(
                        RemoteFileListingRequest(
                            directory: projects, kinds: [.directory, .symlink],
                            maximumEntries: projectListingLimit, maximumScanned: 20_000))
                else { return nil }
                let ordered = Self.byClosestName(listing.entries.map(\.name), to: plan.exactKeys.first ?? "")
                if listing.truncated || listing.scanIncomplete { searchedAll = false }
                for name in ordered where !tried.contains(RemoteFilePath.join(projects, name)) {
                    guard stats < statBudget else {
                        budgetSpent = true
                        return nil
                    }
                    if let found = try await attempt(projects, name) { return found }
                    scanned += 1
                    if scanned.isMultiple(of: ownDirectoryRecheckInterval), let found = try await ownKeysAgain() {
                        return found
                    }
                }
                return nil
            }
            if let found { return .success(found) }
        }
        return .failure(try await missing(searchedAll: searchedAll && !budgetSpent))
    }

    package static let chainRecordProbe = #"[{,]"uuid":""#
    package static let headProbeLimit = 64 << 10
    package static let candidateLimit = 8
    package static let predictedPathLimit = 32
    private static let runningSessionLimit = 50
    private static let runningSessionLength = 16 << 10

    package func predictedPaths(
        sessionID: String, directories: [String], configRoot: String? = nil
    ) async throws -> [String] {
        let keys = Array(Self.plan(directories: directories).exactKeys.prefix(Self.candidateLimit))
        guard !keys.isEmpty else { return [] }
        let configs: [String]
        if let configRoot {
            configs = [configRoot]
        } else {
            let home = try await files.home()
            configs = try await files.configRoots(
                for: .claude, defaultRoot: RemoteFilePath.join(home, ".claude"))
        }
        var paths: [String] = []
        paths.reserveCapacity(min(configs.count * keys.count, Self.predictedPathLimit))
        for key in keys {
            for config in configs {
                paths.append(RemoteFilePath.join(config, "projects", key, "\(sessionID).jsonl"))
                if paths.count >= Self.predictedPathLimit { return paths }
            }
        }
        return paths
    }

    /// Whether Claude Code started the session under `config`: its
    /// `session-env/<id>` is a directory. One the Host won't let Heeler
    /// see is no sign either way.
    private func sessionStarted(config: String, sessionID: String) async throws -> Bool {
        let path = RemoteFilePath.join(config, "session-env", sessionID)
        do {
            if let status = try await files.status(path) {
                return status.kind == nil || status.kind == .directory
            }
            guard WindowsStagePath.windowsPath(fromSFTP: config) != nil else { return false }
            return try await isRunning(config: config, sessionID: sessionID)
        } catch TransportError.hostFileUnreadable {
            return false
        }
    }

    private struct RunningSession: Decodable {
        let sessionId: String
    }

    private func isRunning(config: String, sessionID: String) async throws -> Bool {
        guard let session = ConversationReference.canonicalUUID(sessionID) else { return false }
        let sessions = RemoteFilePath.join(config, "sessions")
        let listing = try await files.list(
            RemoteFileListingRequest(
                directory: sessions, kinds: [.regular], nameSuffixes: [".json"],
                maximumEntries: Self.runningSessionLimit, sortOrder: .newestModifiedFirst))
        for entry in listing?.entries ?? [] {
            let slice = try await files.read(
                RemoteFileRange(
                    path: RemoteFilePath.join(sessions, entry.name), offset: 0,
                    maxBytes: Self.runningSessionLength))
            guard let running = try? JSONDecoder().decode(RunningSession.self, from: slice.data) else { continue }
            if ConversationReference.canonicalUUID(running.sessionId) == session { return true }
        }
        return false
    }

    package struct Plan: Equatable, Sendable {
        /// Directory names to stat directly, most likely first.
        package let exactKeys: [String]
        /// Prefixes of over-long keys whose hash may differ.
        package let longKeyPrefixes: [String]

        package init(exactKeys: [String], longKeyPrefixes: [String]) {
            self.exactKeys = exactKeys
            self.longKeyPrefixes = longKeyPrefixes
        }
    }

    package static func plan(directories: [String]) -> Plan {
        var keys: [String] = []
        var prefixes: [String] = []
        for directory in directories.map(RemoteHostPath.trimmingWindowsSeparators)
        where directory.hasPrefix("/") || RemoteHostPath.isWindowsAbsolute(directory) {
            for key in [
                ClaudeProjectKey.key(forDirectory: directory),
                ClaudeProjectKey.unnormalizedKey(forDirectory: directory),
            ] where !keys.contains(key) {
                keys.append(key)
            }
            if let prefix = ClaudeProjectKey.longKeyPrefix(forDirectory: directory),
                !prefixes.contains(prefix)
            {
                prefixes.append(prefix)
            }
        }
        return Plan(exactKeys: keys, longKeyPrefixes: prefixes)
    }

    /// Names sharing the longest prefix with `key` first, then by name.
    package static func byClosestName(_ names: [String], to key: String) -> [String] {
        let key = Array(key.utf8)
        func shared(_ name: String) -> Int {
            zip(name.utf8, key).prefix { $0 == $1 }.count
        }
        return names
            .map { (name: $0, shared: shared($0)) }
            .sorted { $0.shared != $1.shared ? $0.shared > $1.shared : $0.name < $1.name }
            .map(\.name)
    }

    /// The SDK treats an empty file as "not here": Claude creates the file
    /// before writing its first record.
    package static func isUsable(_ status: RemoteFileStatus) -> Bool {
        (status.kind == nil || status.kind == .regular) && (status.size ?? 0) > 0
    }

    /// Checks the head: the first record naming a session must name this
    /// one, and the first conversation record must not be a subagent's
    /// (subagent transcripts carry their parent's session id). A head with
    /// no complete line to check is accepted on its name.
    private func verify(path: String, sessionID: String) async throws -> Bool {
        var length = 4 << 10
        while true {
            guard let head = try await files.read(path: path, from: 0, to: UInt64(length), chunk: 64 << 10)
            else { return false }
            let verdict = Self.headVerdict(head, sessionID: sessionID)
            if let verdict { return verdict }
            if head.count < length || length >= 64 << 10 { return true }
            length = 64 << 10
        }
    }

    /// True or false once the head decides; nil when it needs more bytes.
    package static func headVerdict(_ head: Data, sessionID: String) -> Bool? {
        var sawSession = false
        var sawChainRecord = false
        for line in JSONLLineFramer.lines(in: head) {
            guard let record = try? JSONDecoder().decode(HeadRecord.self, from: line.data) else {
                continue
            }
            if !sawSession, let id = record.sessionId {
                guard id.lowercased() == sessionID else { return false }
                sawSession = true
            }
            if !sawChainRecord, record.uuid != nil {
                guard record.isSidechain != true, record.agentId == nil else { return false }
                sawChainRecord = true
            }
            if sawSession, sawChainRecord { return true }
        }
        return nil
    }

    private struct HeadRecord: Decodable {
        let sessionId: String?
        let uuid: String?
        let isSidechain: Bool?
        let agentId: String?
    }
}

package struct ClaudeListedTranscript: Hashable, Sendable {
    package let sessionID: String
    package let path: String
    package let modified: UInt32?

    package init(
        sessionID: String,
        path: String,
        modified: UInt32?
    ) {
        self.sessionID = sessionID
        self.path = path
        self.modified = modified
    }
}

package extension ClaudeTranscriptLocator {
    static func transcripts(inProject folder: String, files: ChatHostFiles) async throws -> [ClaudeListedTranscript]? {
        guard
            let entries = try await files.listUUIDNamed(
                RemoteFileListingRequest(
                    directory: folder, kinds: [.regular], nameSuffixes: [".jsonl"],
                    sortOrder: .newestModifiedFirst))
        else { return nil }
        return entries.compactMap { entry in
            guard (entry.status.size ?? 0) > 0,
                let session = ConversationReference.canonicalUUID(String(entry.name.dropLast(".jsonl".count)))
            else { return nil }
            return ClaudeListedTranscript(
                sessionID: session, path: RemoteFilePath.join(folder, entry.name), modified: entry.status.modificationTime)
        }
    }
}
