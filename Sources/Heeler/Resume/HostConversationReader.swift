import Foundation
import OSLog

struct ListedConversation: Identifiable, Hashable, Sendable {
    var conversation: ResumableConversation
    let root: String

    var id: ResumableConversation.ID { conversation.id }
}

struct HostConversationReader: Sendable {
    private static let log = Logger(subsystem: "dev.bybee.heeler", category: "ResumeConversation")

    static let limit = 20
    static let windowDays = 30
    static let headReadBudget = 40
    static let projectFolderLimit = 40
    static let claudeHeadBytes = 64 * 1024
    static let claudeTailBytes = 128 * 1024
    static let codexHeadBytes = 64 * 1024
    static let codexIndexTailBytes = 256 * 1024
    static let agyHeadBytes = 16 * 1024
    static let piHeadBytes = 16 * 1024

    let files: ChatHostFiles
    var now: @Sendable () -> Date = { Date() }

    func scannedConversations(of programs: [ResumableProgram]) async -> [ResumableProgram: [ListedConversation]] {
        guard let scan = files.scanConversations, !programs.isEmpty else { return [:] }
        let cutoff = Self.cutoff(now())
        var roots: [ResumableProgram: [String]] = [:]
        let listing: HostConversationScan.Listing
        do {
            let home = try await files.home()
            for program in programs {
                roots[program] = try await files.configRoots(
                    for: program.agentKind, defaultRoot: RemoteFilePath.join(home, Self.defaultRoot(of: program)))
            }
            listing = try await scan(
                HostConversationScan.Request(
                    roots: Dictionary(uniqueKeysWithValues: roots.map { ($0.key.scanProgram, $0.value) }),
                    windowDays: Self.windowDays, transcriptLimit: Self.limit, headBudget: Self.headReadBudget,
                    claudeHeadBytes: Self.claudeHeadBytes, claudeTailBytes: Self.claudeTailBytes,
                    codexHeadBytes: CodexRolloutHead.byteLimit, codexIndexTailBytes: Self.codexIndexTailBytes,
                    agyHeadBytes: Self.agyHeadBytes, piHeadBytes: Self.piHeadBytes,
                    annotationBytes: AgyAnnotationTitle.maximumAnnotationBytes,
                    nonce: HostConversationScan.makeNonce()))
        } catch {
            if !Task.isCancelled {
                Self.log.notice("Conversation scan failed, reading over SFTP: \(String(describing: error), privacy: .private)")
            }
            return [:]
        }
        var results: [ResumableProgram: [ListedConversation]] = [:]
        for program in programs {
            guard let sections = listing[program.scanProgram] else { continue }
            var found: [ListedConversation] = []
            for (index, section) in sections.enumerated() {
                let account = index == 0 ? nil : section.root
                switch program {
                case .claude: found += claude(scanned: section, account: account, since: cutoff)
                case .codex: found += codex(scanned: section, account: account, since: cutoff)
                case .agy: found += agy(scanned: section, account: account, since: cutoff)
                case .pi, .omp: found += piFamily(program, scanned: section, account: account, since: cutoff)
                }
            }
            if found.isEmpty, sections.contains(where: \.isUnreadable) { continue }
            results[program] = Self.newest(found)
        }
        return results
    }

    func conversations(of program: ResumableProgram) async throws -> [ListedConversation] {
        let home = try await files.home()
        let roots = try await files.configRoots(
            for: program.agentKind, defaultRoot: RemoteFilePath.join(home, Self.defaultRoot(of: program)))
        let today = now()
        let cutoff = Self.cutoff(today)
        var found: [ListedConversation] = []
        var refusal: (any Error)?
        for (index, root) in roots.enumerated() {
            let account = index == 0 ? nil : root
            do {
                switch program {
                case .claude: found += try await claude(in: root, account: account, since: cutoff)
                case .codex: found += try await codex(in: root, account: account, since: cutoff, today: today)
                case .agy: found += try await agy(in: root, account: account, since: cutoff)
                case .pi, .omp: found += try await piFamily(program, in: root, account: account, since: cutoff)
                }
            } catch TransportError.hostFileUnreadable(let status) {
                refusal = refusal ?? TransportError.hostFileUnreadable(status: status)
            }
        }
        if found.isEmpty, let refusal { throw refusal }
        return Self.newest(found)
    }

    private static func newest(_ found: [ListedConversation]) -> [ListedConversation] {
        var seen: Set<ListedConversation.ID> = []
        return Array(
            found.sorted { ($0.conversation.modified ?? .distantPast) > ($1.conversation.modified ?? .distantPast) }
                .filter { seen.insert($0.id).inserted }
                .prefix(limit))
    }

    private static func cutoff(_ today: Date) -> UInt32 {
        UInt32(clamping: Int(today.timeIntervalSince1970) - windowDays * 86_400)
    }

    private func claude(
        scanned section: HostConversationScan.Section, account: String?, since cutoff: UInt32
    ) -> [ListedConversation] {
        section.entries.compactMap { entry in
            guard entry.modified >= cutoff, entry.name.hasSuffix(".jsonl"),
                let session = ConversationReference.canonicalUUID(String(entry.name.dropLast(".jsonl".count)))
            else { return nil }
            var facts = ClaudeFacts()
            for line in entry.lines { facts.fold(ChatLine(offset: 0, data: line)) }
            guard facts.sawRecord else { return nil }
            return ListedConversation(
                conversation: ResumableConversation(
                    program: .claude, sessionID: session, title: facts.title,
                    directory: Self.startDirectory(facts.relocated ?? facts.directory),
                    modified: Self.date(entry.modified), accountDirectory: account),
                root: section.root)
        }
    }

    private func codex(
        scanned section: HostConversationScan.Section, account: String?, since cutoff: UInt32
    ) -> [ListedConversation] {
        var found: [ListedConversation] = []
        var threads: Set<String> = []
        for entry in section.entries where entry.modified >= cutoff && found.count < Self.limit {
            guard let name = CodexRolloutFileName(fileName: entry.name), !name.isCompressed,
                threads.insert(ConversationReference.canonicalUUID(name.threadID) ?? name.threadID).inserted,
                let line = entry.lines.first, let head = CodexRolloutHead.decode(firstLine: line, of: name),
                head.isRoot
            else { continue }
            found.append(
                ListedConversation(
                    conversation: ResumableConversation(
                        program: .codex, sessionID: head.threadID, title: nil,
                        directory: Self.startDirectory(head.cwd), modified: Self.date(entry.modified),
                        accountDirectory: account),
                    root: section.root))
        }
        let names = Self.codexThreadNames(in: section.indexLines.map { ChatLine(offset: 0, data: $0) })
        return found.map { row in
            var row = row
            row.conversation.title = names[row.conversation.sessionID]
            return row
        }
    }

    private func agy(
        scanned section: HostConversationScan.Section, account: String?, since cutoff: UInt32
    ) -> [ListedConversation] {
        var found: [ListedConversation] = []
        for entry in section.entries where entry.modified >= cutoff && found.count < Self.limit {
            guard entry.hasTranscript, let id = ConversationReference.canonicalUUID(entry.name),
                AgyTranscriptLocator.parentSessionID(
                    inHead: Data(entry.lines.joined(separator: [UInt8(ascii: "\n")]))) == nil
            else { continue }
            let title: String? =
                if case .contents(let data) = entry.annotation { AgyAnnotationTitle.parse(data) } else { nil }
            found.append(
                ListedConversation(
                    conversation: ResumableConversation(
                        program: .agy, sessionID: id, title: title, directory: nil,
                        modified: Self.date(entry.modified), accountDirectory: account),
                    root: section.root))
        }
        return found
    }

    private func piFamily(
        _ program: ResumableProgram, scanned section: HostConversationScan.Section, account: String?,
        since cutoff: UInt32
    ) -> [ListedConversation] {
        let sessions = RemoteFilePath.join(section.root, "sessions")
        return section.entries.compactMap { entry in
            guard entry.modified >= cutoff,
                let conversation = Self.piFamilyConversation(
                    program, fileName: entry.name, head: PiSessionHead(lines: entry.lines),
                    modified: entry.modified, account: account)
            else { return nil }
            return ListedConversation(conversation: conversation, root: sessions)
        }
    }

    private static func piFamilyConversation(
        _ program: ResumableProgram, fileName: String, head: PiSessionHead?, modified: UInt32, account: String?
    ) -> ResumableConversation? {
        guard let session = ConversationReference.piSession(inFileName: fileName), let head,
            ConversationReference.canonicalUUID(head.id) == session
        else { return nil }
        return ResumableConversation(
            program: program, sessionID: session, title: head.title, directory: startDirectory(head.directory),
            modified: date(modified), accountDirectory: account)
    }

    private static func defaultRoot(of program: ResumableProgram) -> String {
        switch program {
        case .claude: ".claude"
        case .codex: ".codex"
        case .agy: AgyTranscriptLocator.defaultRoot
        case .pi: ".pi/agent"
        case .omp: ".omp/agent"
        }
    }

    private static func date(_ time: UInt32?) -> Date? {
        time.map { Date(timeIntervalSince1970: TimeInterval($0)) }
    }

    private static func startDirectory(_ path: String?) -> String? {
        guard let path, RemoteHostPath.isAbsolute(path) else { return nil }
        return path
    }

    private func claude(in root: String, account: String?, since cutoff: UInt32) async throws -> [ListedConversation] {
        let projects = RemoteFilePath.join(root, "projects")
        guard
            let listing = try await files.list(
                RemoteFileListingRequest(
                    directory: projects, kinds: [.directory, .symlink],
                    maximumEntries: ChatHostFiles.listingEntryCap, maximumScanned: ChatHostFiles.listingScanCap))
        else { return [] }
        let folders = listing.entries
            .sorted { ($0.status.modificationTime ?? 0) > ($1.status.modificationTime ?? 0) }
            .prefix(Self.projectFolderLimit)
        var transcripts: [ClaudeListedTranscript] = []
        for folder in folders {
            transcripts +=
                try await ClaudeTranscriptLocator.transcripts(
                    inProject: RemoteFilePath.join(projects, folder.name), files: files) ?? []
        }
        let recent = transcripts
            .filter { ($0.modified ?? 0) >= cutoff }
            .sorted { ($0.modified ?? 0) > ($1.modified ?? 0) }
            .prefix(Self.limit)
        var found: [ListedConversation] = []
        for transcript in recent {
            guard let facts = try await claudeFacts(at: transcript.path) else { continue }
            found.append(
                ListedConversation(
                    conversation: ResumableConversation(
                        program: .claude, sessionID: transcript.sessionID, title: facts.title,
                        directory: Self.startDirectory(facts.relocated ?? facts.directory),
                        modified: Self.date(transcript.modified), accountDirectory: account),
                    root: root))
        }
        return found
    }

    private func claudeFacts(at path: String) async throws -> ClaudeFacts? {
        let head = try await files.read(RemoteFileRange(path: path, offset: 0, maxBytes: Self.claudeHeadBytes))
        guard let length = head.length else { return nil }
        var facts = ClaudeFacts()
        facts.fold(head.data, from: 0)
        let headEnd = UInt64(head.data.count)
        if headEnd < length {
            let tailStart = max(headEnd, length > UInt64(Self.claudeTailBytes) ? length - UInt64(Self.claudeTailBytes) : 0)
            let tail = try await files.read(
                RemoteFileRange(path: path, offset: tailStart, maxBytes: Int(length - tailStart)))
            facts.fold(tail.data, from: tailStart)
        }
        return facts.sawRecord ? facts : nil
    }

    private struct ClaudeFacts {
        var directory: String?
        var relocated: String?
        var customTitle: String?
        var aiTitle: String?
        var summary: String?
        var sawRecord = false

        var title: String? { customTitle ?? aiTitle ?? summary }

        mutating func fold(_ data: Data, from offset: UInt64) {
            for line in JSONLLineFramer.lines(in: data, startOffset: offset, dropsLeadingFragment: offset > 0) {
                fold(line)
            }
        }

        mutating func fold(_ line: ChatLine) {
            switch ClaudeLine.decode(line) {
            case .record(let record):
                sawRecord = true
                if directory == nil, let cwd = record.cwd, !cwd.isEmpty { directory = cwd }
            case .metadata(.customTitle(let title)): customTitle = Self.text(title) ?? customTitle
            case .metadata(.aiTitle(let title)): aiTitle = Self.text(title) ?? aiTitle
            case .metadata(.summary(let title)): summary = Self.text(title) ?? summary
            case .metadata(.relocated(let cwd)): relocated = Self.text(cwd) ?? relocated
            case .metadata, .invalid: break
            }
        }

        private static func text(_ value: String) -> String? {
            let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
            return trimmed.isEmpty ? nil : trimmed
        }
    }

    private func codex(
        in root: String, account: String?, since cutoff: UInt32, today: Date
    ) async throws -> [ListedConversation] {
        let days = Set(
            (-1...Self.windowDays).compactMap { CodexTranscriptLocator.dayFolder(in: root, daysBefore: $0, today) })
        let months = Set(days.map { ($0 as NSString).deletingLastPathComponent })
        var folders: [String] = []
        for month in months {
            let listing = try await files.list(RemoteFileListingRequest(directory: month, kinds: [.directory]))
            folders += (listing?.entries ?? []).map { RemoteFilePath.join(month, $0.name) }.filter(days.contains)
        }
        var newestByThread: [String: CodexListedRollout] = [:]
        for folder in folders.sorted(by: >) {
            for rollout in try await CodexTranscriptLocator.rollouts(in: folder, files: files)
            where (rollout.modified ?? 0) >= cutoff {
                let thread = ConversationReference.canonicalUUID(rollout.segment.name.threadID) ?? rollout.segment.name.threadID
                if (newestByThread[thread]?.modified ?? 0) <= (rollout.modified ?? 0) {
                    newestByThread[thread] = rollout
                }
            }
        }
        let recent = newestByThread.values.sorted { ($0.modified ?? 0) > ($1.modified ?? 0) }
        var found: [ListedConversation] = []
        var budget = Self.headReadBudget
        for rollout in recent where budget > 0 && found.count < Self.limit {
            budget -= 1
            guard
                let head = try await CodexRolloutHead.read(
                    rollout.segment, files: files, initialBytes: Self.codexHeadBytes),
                head.isRoot
            else { continue }
            found.append(
                ListedConversation(
                    conversation: ResumableConversation(
                        program: .codex, sessionID: head.threadID, title: nil,
                        directory: Self.startDirectory(head.cwd), modified: Self.date(rollout.modified),
                        accountDirectory: account),
                    root: root))
        }
        guard !found.isEmpty else { return [] }
        let names = (try? await codexThreadNames(in: root)) ?? [:]
        return found.map { row in
            var row = row
            row.conversation.title = names[row.conversation.sessionID]
            return row
        }
    }

    private func codexThreadNames(in root: String) async throws -> [String: String] {
        let path = RemoteFilePath.join(root, "session_index.jsonl")
        guard let size = try await files.status(path)?.size, size > 0 else { return [:] }
        let start = size > UInt64(Self.codexIndexTailBytes) ? size - UInt64(Self.codexIndexTailBytes) : 0
        guard let data = try await files.read(path: path, from: start, to: size, chunk: Self.codexIndexTailBytes)
        else { return [:] }
        return Self.codexThreadNames(
            in: JSONLLineFramer.lines(in: data, startOffset: start, dropsLeadingFragment: start > 0))
    }

    private static func codexThreadNames(in lines: [ChatLine]) -> [String: String] {
        var names: [String: String] = [:]
        for line in lines where !line.isTruncated {
            guard let entry = try? JSONDecoder().decode(CodexIndexEntry.self, from: line.data),
                let id = ConversationReference.canonicalUUID(entry.id),
                let name = entry.threadName?.trimmingCharacters(in: .whitespacesAndNewlines), !name.isEmpty
            else { continue }
            names[id] = name
        }
        return names
    }

    private struct CodexIndexEntry: Decodable {
        let id: String
        let threadName: String?

        private enum CodingKeys: String, CodingKey {
            case id
            case threadName = "thread_name"
        }
    }

    private func agy(in root: String, account: String?, since cutoff: UInt32) async throws -> [ListedConversation] {
        guard
            let entries = try await files.listUUIDNamed(
                RemoteFileListingRequest(
                    directory: RemoteFilePath.join(root, "conversations"), kinds: [.regular],
                    nameSuffixes: [".db", ".db-wal"]))
        else { return [] }
        var latest: [String: UInt32] = [:]
        for entry in entries {
            guard let id = ConversationReference.canonicalUUID(String(entry.name.prefix { $0 != "." })) else { continue }
            latest[id] = max(latest[id] ?? 0, entry.status.modificationTime ?? 0)
        }
        let recent = latest.filter { $0.value >= cutoff }.sorted { $0.value > $1.value }
        var found: [ListedConversation] = []
        var budget = Self.headReadBudget
        for (id, modified) in recent where budget > 0 && found.count < Self.limit {
            budget -= 1
            let transcript = AgyTranscriptLocator.transcriptPath(inFolder: AgyTranscriptLocator.folder(in: root, id: id))
            guard RemoteFilePath.isAcceptable(transcript) else { continue }
            let head = try await files.read(RemoteFileRange(path: transcript, offset: 0, maxBytes: Self.agyHeadBytes))
            guard head.length != nil, !head.data.isEmpty, AgyTranscriptLocator.parentSessionID(inHead: head.data) == nil
            else { continue }
            found.append(
                ListedConversation(
                    conversation: ResumableConversation(
                        program: .agy, sessionID: id, title: await agyTitle(id, in: root), directory: nil,
                        modified: Self.date(modified), accountDirectory: account),
                    root: root))
        }
        return found
    }

    private func piFamily(
        _ program: ResumableProgram, in root: String, account: String?, since cutoff: UInt32
    ) async throws -> [ListedConversation] {
        let sessions = RemoteFilePath.join(root, "sessions")
        guard
            let listing = try await files.list(
                RemoteFileListingRequest(
                    directory: sessions, kinds: [.directory, .symlink],
                    maximumEntries: ChatHostFiles.listingEntryCap, maximumScanned: ChatHostFiles.listingScanCap))
        else { return [] }
        let folders = listing.entries
            .sorted { ($0.status.modificationTime ?? 0) > ($1.status.modificationTime ?? 0) }
            .prefix(Self.projectFolderLimit)
        var transcripts: [(path: String, name: String, modified: UInt32)] = []
        for folder in folders {
            let directory = RemoteFilePath.join(sessions, folder.name)
            let entries = try await files.list(
                RemoteFileListingRequest(directory: directory, kinds: [.regular], nameSuffixes: [".jsonl"]))
            for entry in entries?.entries ?? [] where (entry.status.size ?? 0) > 0 {
                guard let modified = entry.status.modificationTime, modified >= cutoff,
                    ConversationReference.piSession(inFileName: entry.name) != nil
                else { continue }
                transcripts.append((RemoteFilePath.join(directory, entry.name), entry.name, modified))
            }
        }
        var found: [ListedConversation] = []
        for transcript in transcripts.sorted(by: { $0.modified > $1.modified }).prefix(Self.limit) {
            guard RemoteFilePath.isAcceptable(transcript.path) else { continue }
            let head = try await files.read(
                RemoteFileRange(path: transcript.path, offset: 0, maxBytes: Self.piHeadBytes))
            guard
                let conversation = Self.piFamilyConversation(
                    program, fileName: transcript.name, head: PiSessionHead(inHead: head.data),
                    modified: transcript.modified, account: account)
            else { continue }
            found.append(ListedConversation(conversation: conversation, root: sessions))
        }
        return found
    }

    private func agyTitle(_ id: String, in root: String) async -> String? {
        guard case .titled(_, _, let title)? = try? await AgyAnnotationTitle.readAnnotation(in: root, rootID: id, files: files)
        else { return nil }
        return title
    }
}

private extension ResumableProgram {
    var scanProgram: HostConversationScan.Program {
        switch self {
        case .claude: .claude
        case .codex: .codex
        case .agy: .agy
        case .pi: .pi
        case .omp: .omp
        }
    }
}
