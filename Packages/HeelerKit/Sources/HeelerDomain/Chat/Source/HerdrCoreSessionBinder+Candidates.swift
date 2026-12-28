import Foundation
import HeelerCore
import HeelerChatCore
import HeelerTransport

/// A conversation the user could confirm as the one an Agent is in (ADR 0034).
package struct ChatSessionCandidate: Identifiable, Equatable, Sendable {
    /// Why it is listed. None of these says the Agent is in it.
    package enum Origin: Hashable, Sendable {
        /// The Agent's process holds its file open.
        case heldOpen
        /// The Agent's own command line names it, as `agy --conversation <id>` does,
        /// read from the core's record of the Terminal's foreground. It says what the
        /// Agent opened, which `/clear` or `/fork` may have left since.
        case commandLine
        /// A Program Status record names it, which also happens for another
        /// Terminal's session (herdr compatibility).
        case programStatus
        /// One of the newest Transcripts in the Agent's directory.
        case recentTranscript
    }

    package let sessionID: String
    /// Set where the program's reference is its file: Pi and Oh My Pi.
    package let file: String?
    package var title: String?
    package var modified: Date?
    package var origins: Set<Origin>

    package var id: String { sessionID }
    /// How Chat reads this conversation.
    package var conversationID: String { file ?? sessionID }

    package init(
        sessionID: String,
        file: String?,
        title: String? = nil,
        modified: Date? = nil,
        origins: Set<Origin>
    ) {
        self.sessionID = sessionID
        self.file = file
        self.title = title
        self.modified = modified
        self.origins = origins
    }
}

/// One listing for one Agent process: what a confirmation binds to.
package struct ChatSessionCandidates: Equatable, Sendable {
    package let pid: Int
    package let start: String
    /// Where the Agent's own process says its Transcripts are.
    package let transcriptRoot: String?
    /// Where the Agent runs and was started, most current first.
    package let directories: [String]
    /// The core this listing's address means.
    package var core: String?
    package let candidates: [ChatSessionCandidate]

    package init(
        pid: Int,
        start: String,
        transcriptRoot: String?,
        directories: [String],
        core: String? = nil,
        candidates: [ChatSessionCandidate]
    ) {
        self.pid = pid
        self.start = start
        self.transcriptRoot = transcriptRoot
        self.directories = directories
        self.core = core
        self.candidates = candidates
    }
}

package enum ChatCandidatesAnswer: Equatable, Sendable {
    case listed(ChatSessionCandidates)
    /// Every daemon window's sessions look alike, so it gets no list (ADR 0034).
    case sharedDaemon
    /// Nothing on the Host names the Agent's process, which a choice binds to.
    case noProcess
}

/// Lists what a user could confirm when a check finds no exact evidence. It runs
/// only when asked for, and nothing it finds binds: the user reads a conversation
/// before choosing it. One exec, as a check is, then the listings it takes, or for
/// agy one stat of each listed conversation's transcript.
extension HerdrCoreSessionBinder {
    /// The newest Transcripts offered per directory.
    package static let recentCandidateLimit = 12
    /// A Codex rollout's directory takes reading its head, so a listing stops here.
    private static let rolloutHeadBudget = 24
    private static let rolloutDaysBack = 7

    package func candidates(of record: HerdrCoreTerminalRecord) async throws -> ChatCandidatesAnswer {
        var ask = processAsk
        ask.readsOpenFiles = true
        // Past the walk's cap a launcher looks like the Agent, and a daemon under it
        // is out of sight, so what a confirmation would bind to cannot be said.
        guard let tree = try await readTerminalProcesses(of: record, ask: ask), tree.walkAnswered,
            let pid = agentProcess(in: tree), let process = tree.facts[pid], let number = Int(pid),
            case .value(let start) = process.start
        else { return .noProcess }
        if program == .codex, try await isCodexOnSharedDaemon(record, tree: tree, process: process) {
            return .sharedDaemon
        }
        let root = transcriptRoot(of: process)
        if root == nil, program != .opencode { return .noProcess }
        let directories = Self.directories(of: record)
        var found: [String: ChatSessionCandidate] = [:]
        func add(_ session: String, file: String? = nil, origin: ChatSessionCandidate.Origin, modified: UInt32? = nil) {
            var candidate =
                found[session]
                ?? ChatSessionCandidate(sessionID: session, file: file, origins: [])
            candidate.origins.insert(origin)
            if let modified { candidate.modified = Date(timeIntervalSince1970: TimeInterval(modified)) }
            found[session] = candidate
        }

        for held in try await heldConversations(of: process) { add(held.session, file: held.file, origin: .heldOpen) }
        if let named = commandLineConversation(of: record, agent: pid) { add(named, origin: .commandLine) }
        for key in record.records.keys {
            if let session = statusChildConversation(key) { add(session, origin: .programStatus) }
        }
        for recent in try await recentConversations(root: root, process: process, directories: directories) {
            add(recent.session, file: recent.file, origin: .recentTranscript, modified: recent.modified)
            if let title = recent.title { found[recent.session]?.title = title }
        }
        // agy files conversations by id, so no listing dates its rows the way one
        // dates a recent Transcript.
        if program == .agy, let root {
            for session in found.keys.sorted() where found[session]?.modified == nil {
                found[session]?.modified = await antigravityTranscriptTime(session, root: root)
            }
        }

        let ordered = found.values.sorted { lhs, rhs in
            func rank(_ candidate: ChatSessionCandidate) -> Int {
                if candidate.origins.contains(.heldOpen) { return 0 }
                if candidate.origins.contains(.commandLine) { return 1 }
                return candidate.origins.contains(.programStatus) ? 2 : 3
            }
            if rank(lhs) != rank(rhs) { return rank(lhs) < rank(rhs) }
            let (left, right) = (lhs.modified ?? .distantPast, rhs.modified ?? .distantPast)
            return left != right ? left > right : lhs.sessionID < rhs.sessionID
        }
        return .listed(
            ChatSessionCandidates(
                pid: number, start: start, transcriptRoot: root, directories: directories, candidates: ordered))
    }

    private static func directories(of record: HerdrCoreTerminalRecord) -> [String] {
        var directories: [String] = []
        for directory in [record.foreground?.cwd, record.cwd].compactMap({ $0 })
        where RemoteFilePath.isAcceptable(directory) && !directories.contains(directory) {
            directories.append(directory)
        }
        return directories
    }

    private struct Found {
        let session: String
        var file: String?
        var modified: UInt32?
        var title: String?
    }

    /// A Program Status record's key, when it reads as this program's session id.
    /// Grok Build's recorded keys are `s0`, `s1`, which name no conversation
    /// (`host-evidence/grok/s-flag-core-events.ndjson`).
    private func statusChildConversation(_ key: String) -> String? {
        switch program {
        case .claude, .codex, .pi, .omp, .agy: ConversationReference.canonicalUUID(key)
        case .grok: ConversationReference.lowercaseUUID(key)
        case .droid, .devin, .amp: nil
        case .opencode: OpenCodeSessionID(key)?.rawValue
        }
    }

    // MARK: Named on the command line

    /// The conversation `agy --conversation <id>`, or its aliases `--resume` and `-r`,
    /// opened, in any spelling Go's flag package takes, from the argv the core reports
    /// for the Terminal's foreground, the check's own exec reading none. It counts only
    /// while that foreground is the Agent's process, so a shell's, launcher's or
    /// wrapper's argv never does. On Linux a second agy on a conversation already open
    /// holds its database for about 30 s after it starts, then none of its files (agy
    /// 1.5.3 and 1.5.23, ADR 0034), so this is what names it there. `agy -c` names
    /// none. The last flag counts, as a later flag replaces an earlier one.
    private func commandLineConversation(of record: HerdrCoreTerminalRecord, agent pid: String) -> String? {
        guard program == .agy, let foreground = record.foreground, foreground.pid.map(String.init) == pid else {
            return nil
        }
        var named: String?
        var arguments = foreground.argv.dropFirst().makeIterator()
        while let argument = arguments.next() {
            guard let flag = Self.antigravityFlag(argument), Self.antigravityConversationIDFlags.contains(flag.name)
            else { continue }
            named = flag.value ?? arguments.next() ?? ""
        }
        return named.flatMap(ConversationReference.canonicalUUID)
    }

    // MARK: Held open

    private func heldConversations(of process: HostProcessReader.Facts) async throws -> [Found] {
        guard case .value(let paths) = process.openFiles else { return [] }
        if program == .codex { return try await heldCodexRoots(of: process) }
        if program == .grok { return try await heldGrokSessions(paths) }
        var seen = Set<String>()
        return paths.compactMap { path -> Found? in
            guard let found = heldConversation(path), seen.insert(found.session).inserted else { return nil }
            return found
        }
    }

    private func heldConversation(_ path: String) -> Found? {
        let parts = path.split(separator: "/").map(String.init)
        guard let leaf = parts.last else { return nil }
        switch program {
        case .claude:
            guard path.contains("/projects/"), !path.contains("/subagents/"), leaf.hasSuffix(".jsonl"),
                let session = ConversationReference.canonicalUUID(String(leaf.dropLast(".jsonl".count)))
            else { return nil }
            return Found(session: session)
        case .opencode:
            for part in parts.reversed() {
                let stem = part.split(separator: ".").first.map(String.init) ?? part
                if let session = OpenCodeSessionID(stem) { return Found(session: session.rawValue) }
            }
            return nil
        case .pi, .omp:
            guard let session = ConversationReference.piSession(inFileName: leaf), RemoteFilePath.isAcceptable(path) else { return nil }
            return Found(session: session, file: path)
        case .agy:
            return Self.antigravityConversation(held: path).map { Found(session: $0) }
        case .codex, .grok, .droid, .devin, .amp:
            return nil
        }
    }

    private func heldGrokSessions(_ paths: [String]) async throws -> [Found] {
        var seen = Set<String>()
        var found: [Found] = []
        for path in paths {
            let store = GrokStoreLocator.folder(ofLease: path)
            let parts = path.split(separator: "/")
            guard store != nil || parts.count >= 4 && parts[parts.count - 4] == "sessions",
                let name = store.map({ $0.split(separator: "/").last }) ?? parts[parts.count - 2],
                let session = ConversationReference.lowercaseUUID(String(name)), seen.insert(session).inserted
            else { continue }
            if let store, try await GrokStoreSummary.readListed(folder: store, files: files) == nil { continue }
            found.append(Found(session: session))
        }
        return found
    }

    private func heldCodexRoots(of process: HostProcessReader.Facts) async throws -> [Found] {
        var found: [Found] = []
        for rollout in Self.rollouts(heldBy: process).prefix(Self.heldRolloutLimit) {
            guard let head = try await CodexRolloutHead.read(rollout, files: files), head.isRoot else { continue }
            found.append(Found(session: head.threadID))
        }
        return found
    }

    // MARK: Recent in the directory

    private func recentConversations(
        root: String?, process: HostProcessReader.Facts, directories: [String]
    ) async throws -> [Found] {
        switch program {
        case .claude: return try await recentClaudeCode(root: root, directories: directories)
        case .codex: return try await recentCodex(root: root, directories: directories)
        case .grok: return try await recentGrokBuild(root: root, directories: directories)
        case .opencode: return try await recentOpenCode(directories: directories)
        case .pi, .omp:
            let home: String? =
                if case .value(let home)? = process.variables[Self.homeVariable] { home } else { nil }
            return try await recentPiFamily(root: root, home: home, directories: directories)
        // agy files conversations by id, not by directory. Its `history.jsonl`
        // names a workspace, but it is one log for every agy on the data root,
        // with no end to its size, and a new conversation's first prompt carries
        // no id, so the conversation just started here is the one it cannot name
        // (agy 1.5.3, `docs/research/antigravity-cli-transcript-format.md`). The
        // list holds what the process has open and what its command line names,
        // each dated by one stat of its transcript.
        case .agy, .droid, .devin, .amp: return []
        }
    }

    /// When an agy conversation last changed: its transcript's modification time, by
    /// one stat and no read. The date only adds to a row the user previews before
    /// choosing it, so a failed stat or a transcript not yet written leaves the row
    /// listed without one, where a failed listing fails the whole list.
    private func antigravityTranscriptTime(_ session: String, root: String) async -> Date? {
        let path = AgyTranscriptLocator.transcriptPath(inFolder: AgyTranscriptLocator.folder(in: root, id: session))
        guard RemoteFilePath.isAcceptable(path), let status = try? await files.status(path),
            status.kind == nil || status.kind == .regular, let time = status.modificationTime
        else { return nil }
        return Date(timeIntervalSince1970: TimeInterval(time))
    }

    private static func newest(_ found: [Found]) -> [Found] {
        Array(found.sorted { ($0.modified ?? 0) > ($1.modified ?? 0) }.prefix(recentCandidateLimit))
    }

    private static let antigravityFolderBudget = 32
    private static let antigravityHeadBytes = 8 << 10

    package func recentSwitchCandidates(root: String?, directories: [String]) async throws -> [ChatSessionCandidate] {
        var found: [Found] = []
        switch program {
        case .claude: found = try await recentClaudeCode(root: root, directories: directories)
        case .codex: found = try await recentCodex(root: root, directories: directories)
        case .agy: found = try await recentAntigravity(root: root)
        case .pi, .omp:
            found = try await recentPiFamily(root: root, home: try? await files.home(), directories: directories)
        case .grok: found = try await recentGrokBuild(root: root, directories: directories)
        case .droid: found = try await recentDroid(folder: root, home: try? await files.home(), directories: directories)
        case .devin: found = try await recentDevin(root: root, directories: directories)
        case .opencode, .amp: break
        }
        return found.map { found in
            ChatSessionCandidate(
                sessionID: found.session, file: found.file, title: found.title,
                modified: found.modified.map { Date(timeIntervalSince1970: TimeInterval($0)) },
                origins: [.recentTranscript])
        }
    }

    private func recentAntigravity(root: String?) async throws -> [Found] {
        guard let root else { return [] }
        let brain = RemoteFilePath.join(root, "brain")
        guard RemoteFilePath.isAcceptable(brain),
            let listing = try await files.list(
                RemoteFileListingRequest(
                    directory: brain, kinds: [.directory], maximumEntries: 5_000,
                    sortOrder: .newestModifiedFirst))
        else { return [] }
        let folders = listing.entries
            .compactMap { entry -> (session: String, modified: UInt32)? in
                guard let session = ConversationReference.canonicalUUID(entry.name) else { return nil }
                return (session, entry.status.modificationTime ?? 0)
            }
            .sorted { $0.modified > $1.modified }
            .prefix(Self.antigravityFolderBudget)
        var found: [Found] = []
        for folder in folders {
            let path = AgyTranscriptLocator.transcriptPath(
                inFolder: AgyTranscriptLocator.folder(in: root, id: folder.session))
            guard RemoteFilePath.isAcceptable(path), let status = try? await files.status(path),
                status.kind == nil || status.kind == .regular, (status.size ?? 0) > 0,
                let modified = status.modificationTime,
                let head = try? await files.read(
                    RemoteFileRange(path: path, offset: 0, maxBytes: Self.antigravityHeadBytes)),
                AgyTranscriptLocator.parentSessionID(inHead: head.data) == nil
            else { continue }
            found.append(Found(session: folder.session, modified: modified))
        }
        return Self.newest(found)
    }

    private func recentClaudeCode(root: String?, directories: [String]) async throws -> [Found] {
        guard let root else { return [] }
        let projects = RemoteFilePath.join(root, "projects")
        let plan = ClaudeTranscriptLocator.plan(directories: directories)
        var found: [Found] = []
        var sawFolder = false
        func listTranscripts(in key: String) async throws {
            guard
                let transcripts = try await ClaudeTranscriptLocator.transcripts(
                    inProject: RemoteFilePath.join(projects, key), files: files)
            else { return }
            sawFolder = true
            found += transcripts.map { Found(session: $0.sessionID, modified: $0.modified) }
        }
        for key in plan.exactKeys { try await listTranscripts(in: key) }
        // A long directory's hash differs by how Claude Code was built, so its folder
        // goes by the prefix, as when a Transcript is read. A directory sharing that
        // whole prefix lists here too, and a choice of it binds only as any pick does.
        for prefix in plan.longKeyPrefixes where !sawFolder {
            let listing = try await files.list(
                RemoteFileListingRequest(
                    directory: projects, kinds: [.directory, .symlink], namePrefix: prefix, maximumEntries: 100))
            for entry in listing?.entries ?? [] { try await listTranscripts(in: entry.name) }
        }
        return Self.newest(found)
    }

    /// Codex files by day rather than by directory, so a rollout counts once its
    /// `session_meta` says it started here. The Host's clock names the folders, and
    /// a week back from this device's clock covers any zone.
    private func recentCodex(root: String?, directories: [String]) async throws -> [Found] {
        guard let root else { return [] }
        let today = now()
        var budget = Self.rolloutHeadBudget
        var found: [Found] = []
        for back in -1...Self.rolloutDaysBack where budget > 0 && found.count < Self.recentCandidateLimit {
            guard let folder = CodexTranscriptLocator.dayFolder(in: root, daysBefore: back, today) else { continue }
            for rollout in try await CodexTranscriptLocator.rollouts(in: folder, files: files)
            where budget > 0 && found.count < Self.recentCandidateLimit {
                budget -= 1
                guard
                    let head = try await CodexRolloutHead.read(rollout.segment, files: files),
                    head.isRoot, let directory = head.directory, directories.contains(directory)
                else { continue }
                found.append(Found(session: head.threadID, modified: rollout.modified))
            }
        }
        return found
    }

    /// A directory past Grok's longest group name files under a slug and hash, whose
    /// `.cwd` a listing would have to read. Those offer what the process holds.
    private func recentGrokBuild(root: String?, directories: [String]) async throws -> [Found] {
        guard let root else { return [] }
        let directories = directories.map(RemoteHostPath.trimmingWindowsSeparators)
        let stores = try await files.grokStoreFolders(inHome: root)
        var folders = stores.map { session, entry in
            (
                path: RemoteFilePath.join(GrokStoreLocator.sessions(inHome: root), entry.name), session: session,
                modified: entry.status.modificationTime, isStore: true
            )
        }
        for directory in directories {
            guard let group = GrokTranscriptLocator.groupName(forDirectory: directory) else { continue }
            let folder = RemoteFilePath.join(root, "sessions", group)
            let listing = try await files.list(RemoteFileListingRequest(directory: folder, kinds: [.directory]))
            for entry in listing?.entries ?? [] {
                if let session = ConversationReference.lowercaseUUID(entry.name), stores[session] == nil {
                    folders.append(
                        (RemoteFilePath.join(folder, entry.name), session, entry.status.modificationTime, false))
                }
            }
        }
        var found: [Found] = []
        for folder in folders.sorted(by: { ($0.modified ?? 0) > ($1.modified ?? 0) }).prefix(Self.summaryReadBudget)
        where found.count < Self.recentCandidateLimit {
            if folder.isStore {
                if let summary = try? await GrokStoreSummary.readListed(folder: folder.path, files: files),
                    let directory = summary.directory.map(RemoteHostPath.trimmingWindowsSeparators),
                    directories.contains(directory)
                {
                    found.append(Found(session: folder.session, modified: folder.modified, title: summary.title))
                }
                continue
            }
            let path = RemoteFilePath.join(folder.path, GrokSessionSummary.fileName)
            guard RemoteFilePath.isAcceptable(path),
                let head = try? await files.read(
                    RemoteFileRange(path: path, offset: 0, maxBytes: GrokSessionSummary.byteLimit))
            else { continue }
            if head.length != nil, let summary = GrokSessionSummary(head.data) {
                guard summary.id == folder.session, summary.isListed else { continue }
                found.append(Found(session: folder.session, modified: folder.modified, title: summary.title))
            } else {
                found.append(Found(session: folder.session, modified: folder.modified))
            }
        }
        return found
    }

    private static let summaryReadBudget = 24

    private func recentDroid(folder: String?, home: String?, directories: [String]) async throws -> [Found] {
        var folders: [String] = []
        if let folder { folders.append(folder) }
        if let home {
            let sessions = RemoteFilePath.join(home, ".factory", "sessions")
            for project in directories.compactMap(DroidTranscriptLocator.projectFolder) {
                let path = RemoteFilePath.join(sessions, project)
                if !folders.contains(path) { folders.append(path) }
            }
        }
        var transcripts: [(path: String, session: String, modified: UInt32?)] = []
        for folder in folders where RemoteFilePath.isAcceptable(folder) {
            let listing = try await files.list(
                RemoteFileListingRequest(directory: folder, kinds: [.regular], nameSuffixes: [".jsonl"]))
            for entry in listing?.entries ?? [] where (entry.status.size ?? 0) > 0 {
                guard let session = ConversationReference.canonicalUUID(String(entry.name.dropLast(".jsonl".count)))
                else { continue }
                transcripts.append((RemoteFilePath.join(folder, entry.name), session, entry.status.modificationTime))
            }
        }
        var found: [Found] = []
        for transcript in transcripts.sorted(by: { ($0.modified ?? 0) > ($1.modified ?? 0) })
            .prefix(Self.summaryReadBudget) where found.count < Self.recentCandidateLimit
        {
            guard RemoteFilePath.isAcceptable(transcript.path),
                let head = try? await files.read(
                    RemoteFileRange(path: transcript.path, offset: 0, maxBytes: DroidSessionStart.byteLimit)),
                DroidSessionStart.mayHoldPrompt(head.data),
                let start = DroidSessionStart(firstLine: head.data), start.id == transcript.session, !start.isChild
            else { continue }
            found.append(Found(session: transcript.session, modified: transcript.modified, title: start.title))
        }
        return found
    }

    private func recentDevin(root: String?, directories: [String]) async throws -> [Found] {
        guard let root, let query = files.queryDevin, !directories.isEmpty else { return [] }
        let page = try await query(
            .listing(root: root, since: 0, limit: Self.recentCandidateLimit, directories: Array(directories.prefix(8))))
        return (page.sessions ?? []).compactMap { row in
            guard let session = DevinSession.id(row.id) else { return nil }
            let title = row.title?.trimmingCharacters(in: .whitespacesAndNewlines)
            return Found(
                session: session, modified: UInt32(clamping: row.updated), title: title?.isEmpty == false ? title : nil)
        }
    }

    private func recentOpenCode(directories: [String]) async throws -> [Found] {
        guard let query = files.queryOpenCode else { return [] }
        var found: [Found] = []
        for directory in directories {
            let request = OpenCodeQuery(session: nil, kind: .recentSessions(directory: directory, limit: Self.recentCandidateLimit))
            // A store Heeler can't read isn't a directory with no conversations.
            let records: OpenCodeRecords
            switch try await query(request) {
            case .records(let answer): records = answer
            case .unavailable(let problem): throw OpenCodeRecordSource.unavailable(problem)
            // A listing names no session and has no cursor, so these aren't its answers.
            case .unchanged, .sessionMissing, .sessionParts: continue
            }
            for row in records.recentSessions {
                guard let session = OpenCodeSessionID(row.id) else { continue }
                found.append(
                    Found(
                        session: session.rawValue, modified: UInt32(clamping: row.updated / 1000),
                        title: row.title))
            }
        }
        return Self.newest(found)
    }

    private func recentPiFamily(root: String?, home: String?, directories: [String]) async throws -> [Found] {
        guard let root else { return [] }
        let directories = directories.map(PiTranscriptLocator.hostDirectory)
        var folders = directories.map { RemoteFilePath.join(root, PiTranscriptLocator.projectKey($0)) }
        // A folder from `PI_CODING_AGENT_SESSION_DIR` holds its files directly.
        folders.append(root)
        // Oh My Pi also uses home-relative keys in recent releases.
        if program == .omp, let home {
            folders += directories.compactMap { PiTranscriptLocator.homeRelativeKey(forDirectory: $0, home: home) }
                .map { RemoteFilePath.join(root, $0) }
        }
        var found: [Found] = []
        for folder in folders {
            let listing = try await files.list(
                RemoteFileListingRequest(directory: folder, kinds: [.regular], nameSuffixes: [".jsonl"]))
            for entry in listing?.entries ?? [] where (entry.status.size ?? 0) > 0 {
                let path = RemoteFilePath.join(folder, entry.name)
                if let session = ConversationReference.piSession(inFileName: entry.name), RemoteFilePath.isAcceptable(path) {
                    found.append(Found(session: session, file: path, modified: entry.status.modificationTime))
                }
            }
        }
        return Self.newest(found)
    }
}
