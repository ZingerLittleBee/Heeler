import Foundation
import OSLog
import HeelerCore
import HeelerChatCore

package struct ListedConversation: Identifiable, Hashable, Sendable {
    package var conversation: ResumableConversation
    package let root: String

    package var id: ResumableConversation.ID { conversation.id }

    package init(
        conversation: ResumableConversation,
        root: String
    ) {
        self.conversation = conversation
        self.root = root
    }
}

package struct HostConversationReader: Sendable {
    private static let log = Logger(subsystem: "dev.bybee.heeler", category: "ResumeConversation")

    package static let limit = 20
    package static let windowDays = 30
    package static let headReadBudget = 40
    package static let projectFolderLimit = 40
    package static let claudeHeadBytes = 64 * 1024
    package static let claudeTailBytes = 128 * 1024
    package static let codexHeadBytes = 64 * 1024
    package static let codexIndexTailBytes = 256 * 1024
    package static let agyHeadBytes = 16 * 1024
    package static let piHeadBytes = 16 * 1024
    package static let devinRoot = DevinSession.defaultRoot

    /// Each Load Older adds one page of `limit` rows per program, up to this many.
    package static let maxScanLimit = 400

    package let files: ChatHostFiles
    package var now: @Sendable () -> Date = { Date() }
    /// How many conversations a program may list: `limit`, or more once the
    /// sheet has loaded older ones.
    package let scanLimit: Int

    private var headBudget: Int { max(Self.headReadBudget, scanLimit * 2) }
    private var projectFolders: Int { max(Self.projectFolderLimit, scanLimit) }

    package init(
        files: ChatHostFiles,
        scanLimit: Int = HostConversationReader.limit,
        now: @escaping @Sendable () -> Date = { Date() }
    ) {
        self.files = files
        self.scanLimit = min(max(scanLimit, 1), Self.maxScanLimit)
        self.now = now
    }

    package func scannedConversations(
        of programs: [ResumableProgram]
    ) async -> [ResumableProgram: Result<[ListedConversation], any Error>] {
        let programs = programs.filter { $0.scanProgram != nil }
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
                    roots: Dictionary(
                        uniqueKeysWithValues: roots.compactMap { root in root.key.scanProgram.map { ($0, root.value) } }),
                    windowDays: Self.windowDays, transcriptLimit: scanLimit, headBudget: headBudget,
                    claudeHeadBytes: Self.claudeHeadBytes, claudeTailBytes: Self.claudeTailBytes,
                    codexHeadBytes: CodexRolloutHead.byteLimit, codexIndexTailBytes: Self.codexIndexTailBytes,
                    agyHeadBytes: Self.agyHeadBytes, piHeadBytes: Self.piHeadBytes,
                    grokSummaryBytes: GrokSessionSummary.byteLimit, droidHeadBytes: DroidSessionStart.byteLimit,
                    annotationBytes: AgyAnnotationTitle.maximumAnnotationBytes,
                    nonce: HostConversationScan.makeNonce()))
        } catch {
            if !Task.isCancelled {
                Self.log.notice("Conversation scan failed, reading over SFTP: \(String(describing: error), privacy: .private)")
            }
            return [:]
        }
        var results: [ResumableProgram: Result<[ListedConversation], any Error>] = [:]
        for program in programs {
            guard let scanProgram = program.scanProgram, let sections = listing[scanProgram] else { continue }
            var found: [ListedConversation] = []
            var failure: (any Error)?
            for (index, section) in sections.enumerated() {
                let account = index == 0 ? nil : section.root
                switch program {
                case .claude: found += claude(scanned: section, account: account, since: cutoff)
                case .codex: found += codex(scanned: section, account: account, since: cutoff)
                case .agy: found += agy(scanned: section, account: account, since: cutoff)
                case .pi, .omp: found += piFamily(program, scanned: section, account: account, since: cutoff)
                case .grok: found += grok(scanned: section, account: account, since: cutoff)
                case .droid: found += droid(scanned: section, account: account, since: cutoff)
                case .amp:
                    do {
                        found += try Self.ampThreads(scanned: section, since: cutoff)
                    } catch {
                        failure = failure ?? error
                    }
                case .opencode, .devin: break
                }
            }
            if found.isEmpty, let failure {
                results[program] = .failure(failure)
                continue
            }
            if found.isEmpty, sections.contains(where: \.isUnreadable) { continue }
            results[program] = .success(newest(found))
        }
        return results
    }

    package func conversations(of program: ResumableProgram) async throws -> [ListedConversation] {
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
                case .grok: found += try await grok(in: root, account: account, since: cutoff)
                case .droid: found += try await droid(in: root, account: account, since: cutoff)
                case .opencode: found += try await openCode(root: root, since: cutoff)
                case .devin: found += try await devin(in: root, since: cutoff)
                case .amp: throw ResumeFailure(message: Self.ampUnlisted)
                }
            } catch TransportError.hostFileUnreadable(let status) {
                refusal = refusal ?? TransportError.hostFileUnreadable(status: status)
            }
        }
        if found.isEmpty, let refusal { throw refusal }
        return newest(found)
    }

    private func newest(_ found: [ListedConversation]) -> [ListedConversation] {
        var seen: Set<ListedConversation.ID> = []
        return Array(
            found.sorted { ($0.conversation.modified ?? .distantPast) > ($1.conversation.modified ?? .distantPast) }
                .filter { seen.insert($0.id).inserted }
                .prefix(scanLimit))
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
        for entry in section.entries where entry.modified >= cutoff && found.count < scanLimit {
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
        for entry in section.entries where entry.modified >= cutoff && found.count < scanLimit {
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
        case .grok: ".grok"
        case .droid: ".factory"
        case .opencode: ".local/share/opencode"
        case .devin: devinRoot
        case .amp: ".local/share/amp"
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
                    maximumEntries: ChatHostFiles.listingEntryCap, maximumScanned: ChatHostFiles.listingScanCap,
                    sortOrder: .newestModifiedFirst))
        else { return [] }
        let folders = listing.entries
            .sorted { ($0.status.modificationTime ?? 0) > ($1.status.modificationTime ?? 0) }
            .prefix(projectFolders)
        var transcripts: [ClaudeListedTranscript] = []
        for folder in folders {
            transcripts +=
                try await ClaudeTranscriptLocator.transcripts(
                    inProject: RemoteFilePath.join(projects, folder.name), files: files) ?? []
        }
        let recent = transcripts
            .filter { ($0.modified ?? 0) >= cutoff }
            .sorted { ($0.modified ?? 0) > ($1.modified ?? 0) }
            .prefix(scanLimit)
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
        var budget = headBudget
        for rollout in recent where budget > 0 && found.count < scanLimit {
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
                    nameSuffixes: [".db", ".db-wal"], sortOrder: .newestModifiedFirst))
        else { return [] }
        var latest: [String: UInt32] = [:]
        for entry in entries {
            guard let id = ConversationReference.canonicalUUID(String(entry.name.prefix { $0 != "." })) else { continue }
            latest[id] = max(latest[id] ?? 0, entry.status.modificationTime ?? 0)
        }
        let recent = latest.filter { $0.value >= cutoff }.sorted { $0.value > $1.value }
        var found: [ListedConversation] = []
        var budget = headBudget
        for (id, modified) in recent where budget > 0 && found.count < scanLimit {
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
                    maximumEntries: ChatHostFiles.listingEntryCap, maximumScanned: ChatHostFiles.listingScanCap,
                    sortOrder: .newestModifiedFirst))
        else { return [] }
        let folders = listing.entries
            .sorted { ($0.status.modificationTime ?? 0) > ($1.status.modificationTime ?? 0) }
            .prefix(projectFolders)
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
        for transcript in transcripts.sorted(by: { $0.modified > $1.modified }).prefix(scanLimit) {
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

    private func grok(
        scanned section: HostConversationScan.Section, account: String?, since cutoff: UInt32
    ) -> [ListedConversation] {
        section.entries.compactMap { entry in
            guard entry.modified >= cutoff, let line = entry.lines.first, let summary = GrokSessionSummary(line),
                summary.isListed, summary.id == entry.name
            else { return nil }
            return ListedConversation(
                conversation: Self.grokConversation(summary, modified: entry.modified, account: account),
                root: section.root)
        }
    }

    private func grok(in root: String, account: String?, since cutoff: UInt32) async throws -> [ListedConversation] {
        let sessions = RemoteFilePath.join(root, "sessions")
        guard
            let listing = try await files.list(
                RemoteFileListingRequest(
                    directory: sessions, kinds: [.directory, .symlink],
                    maximumEntries: ChatHostFiles.listingEntryCap, maximumScanned: ChatHostFiles.listingScanCap,
                    sortOrder: .newestModifiedFirst))
        else { return [] }
        let groups = listing.entries
            .sorted { ($0.status.modificationTime ?? 0) > ($1.status.modificationTime ?? 0) }
            .prefix(projectFolders)
        var folders: [(path: String, id: String, modified: UInt32)] = []
        for group in groups {
            let directory = RemoteFilePath.join(sessions, group.name)
            let entries = try await files.list(RemoteFileListingRequest(directory: directory, kinds: [.directory]))
            for entry in entries?.entries ?? [] {
                guard let id = ConversationReference.lowercaseUUID(entry.name),
                    let modified = entry.status.modificationTime, modified >= cutoff
                else { continue }
                folders.append((RemoteFilePath.join(directory, entry.name), id, modified))
            }
        }
        var found: [ListedConversation] = []
        for folder in folders.sorted(by: { $0.modified > $1.modified }).prefix(headBudget)
        where found.count < scanLimit {
            let path = RemoteFilePath.join(folder.path, GrokSessionSummary.fileName)
            guard RemoteFilePath.isAcceptable(path) else { continue }
            let head = try await files.read(RemoteFileRange(path: path, offset: 0, maxBytes: GrokSessionSummary.byteLimit))
            guard let length = head.length, length <= UInt64(GrokSessionSummary.byteLimit),
                let summary = GrokSessionSummary(head.data), summary.isListed, summary.id == folder.id
            else { continue }
            found.append(
                ListedConversation(
                    conversation: Self.grokConversation(summary, modified: folder.modified, account: account),
                    root: root))
        }
        return found
    }

    private static func grokConversation(
        _ summary: GrokSessionSummary, modified: UInt32, account: String?
    ) -> ResumableConversation {
        ResumableConversation(
            program: .grok, sessionID: summary.id, title: summary.title, directory: startDirectory(summary.directory),
            modified: date(modified), accountDirectory: account)
    }

    private func droid(
        scanned section: HostConversationScan.Section, account: String?, since cutoff: UInt32
    ) -> [ListedConversation] {
        let sessions = RemoteFilePath.join(section.root, "sessions")
        return section.entries.compactMap { entry in
            guard entry.modified >= cutoff, let folder = entry.folder, let line = entry.lines.first,
                let conversation = Self.droidConversation(
                    fileName: entry.name, start: DroidSessionStart(firstLine: line), modified: entry.modified,
                    account: account)
            else { return nil }
            return ListedConversation(conversation: conversation, root: RemoteFilePath.join(sessions, folder))
        }
    }

    private func droid(in root: String, account: String?, since cutoff: UInt32) async throws -> [ListedConversation] {
        let sessions = RemoteFilePath.join(root, "sessions")
        guard
            let listing = try await files.list(
                RemoteFileListingRequest(
                    directory: sessions, kinds: [.directory, .symlink],
                    maximumEntries: ChatHostFiles.listingEntryCap, maximumScanned: ChatHostFiles.listingScanCap,
                    sortOrder: .newestModifiedFirst))
        else { return [] }
        let folders = listing.entries
            .filter { $0.name.hasPrefix("-") }
            .sorted { ($0.status.modificationTime ?? 0) > ($1.status.modificationTime ?? 0) }
            .prefix(projectFolders)
        var transcripts: [(folder: String, name: String, modified: UInt32)] = []
        for folder in folders {
            let directory = RemoteFilePath.join(sessions, folder.name)
            let entries = try await files.list(
                RemoteFileListingRequest(directory: directory, kinds: [.regular], nameSuffixes: [".jsonl"]))
            for entry in entries?.entries ?? [] where (entry.status.size ?? 0) > 0 {
                guard let modified = entry.status.modificationTime, modified >= cutoff,
                    ConversationReference.canonicalUUID(String(entry.name.dropLast(".jsonl".count))) != nil
                else { continue }
                transcripts.append((directory, entry.name, modified))
            }
        }
        var found: [ListedConversation] = []
        for transcript in transcripts.sorted(by: { $0.modified > $1.modified }).prefix(headBudget)
        where found.count < scanLimit {
            let path = RemoteFilePath.join(transcript.folder, transcript.name)
            guard RemoteFilePath.isAcceptable(path) else { continue }
            let head = try await files.read(RemoteFileRange(path: path, offset: 0, maxBytes: DroidSessionStart.byteLimit))
            guard DroidSessionStart.mayHoldPrompt(head.data),
                let conversation = Self.droidConversation(
                    fileName: transcript.name, start: DroidSessionStart(firstLine: head.data),
                    modified: transcript.modified, account: account)
            else { continue }
            found.append(ListedConversation(conversation: conversation, root: transcript.folder))
        }
        return found
    }

    private static func droidConversation(
        fileName: String, start: DroidSessionStart?, modified: UInt32, account: String?
    ) -> ResumableConversation? {
        guard fileName.hasSuffix(".jsonl"), let start, !start.isChild,
            ConversationReference.canonicalUUID(String(fileName.dropLast(".jsonl".count))) == start.id
        else { return nil }
        return ResumableConversation(
            program: .droid, sessionID: start.id, title: start.title, directory: startDirectory(start.directory),
            modified: date(modified), accountDirectory: account)
    }

    private func openCode(root: String, since cutoff: UInt32) async throws -> [ListedConversation] {
        guard let query = files.queryOpenCode else {
            throw TransportError.hostFeatureUnavailable(feature: String(localized: "OpenCode Chat"))
        }
        var tables = OpenCodeQuery.Tables.v2
        while true {
            let request = OpenCodeQuery(
                session: nil, kind: .savedSessions(since: Int64(cutoff) * 1000, limit: scanLimit), tables: tables,
                readsClosedStore: true)
            switch try await query(request) {
            case .records(let records):
                return records.recentSessions.compactMap { row in
                    guard let session = OpenCodeSessionID(row.id) else { return nil }
                    let title = row.title?.trimmingCharacters(in: .whitespacesAndNewlines)
                    return ListedConversation(
                        conversation: ResumableConversation(
                            program: .opencode, sessionID: session.rawValue,
                            title: title?.isEmpty == false ? title : nil, directory: Self.startDirectory(row.directory),
                            modified: Date(timeIntervalSince1970: TimeInterval(row.updated) / 1000)),
                        root: root)
                }
            case .unavailable(.olderOpenCode) where tables == .v2:
                tables = .v1
            case .unavailable(.noStore):
                return []
            case .unavailable(let problem):
                throw OpenCodeRecordSource.unavailable(problem)
            case .unchanged, .sessionMissing:
                return []
            }
        }
    }

    private func devin(in root: String, since cutoff: UInt32) async throws -> [ListedConversation] {
        guard let query = files.queryDevin else {
            throw TransportError.hostFeatureUnavailable(feature: String(localized: "Devin Chat"))
        }
        let page = try await query(.listing(root: root, since: Int(cutoff), limit: scanLimit))
        return (page.sessions ?? []).compactMap { row in
            guard let session = DevinSession.id(row.id) else { return nil }
            let title = row.title?.trimmingCharacters(in: .whitespacesAndNewlines)
            return ListedConversation(
                conversation: ResumableConversation(
                    program: .devin, sessionID: session, title: title?.isEmpty == false ? title : nil,
                    directory: Self.startDirectory(row.directory), modified: Self.date(UInt32(clamping: row.updated))),
                root: root)
        }
    }

    private static var ampUnlisted: String {
        String(localized: "Heeler lists Amp threads by running amp on a macOS or Linux Host, and couldn't run it here.")
    }

    private static func ampThreads(
        scanned section: HostConversationScan.Section, since cutoff: UInt32
    ) throws -> [ListedConversation] {
        guard let status = section.exitStatus else { return [] }
        guard status == 0 else {
            let detail = section.errors.lazy
                .map { String(decoding: $0, as: UTF8.self).trimmingCharacters(in: .whitespaces) }
                .first { !$0.isEmpty }
                .map { String($0.prefix(200)) }
            switch status {
            case 127:
                throw ResumeFailure(message: String(localized: "Heeler couldn't find amp on this Host."))
            case 2 where detail == nil:
                throw ResumeFailure(message: String(localized: "Heeler couldn't read Amp's installation ID on this Host."))
            case 143 where detail == nil:
                throw ResumeFailure(
                    message: String(localized: "Amp didn't list its threads within \(HostConversationScan.ampSeconds) seconds."))
            default:
                throw ResumeFailure(
                    message: detail.map { String(localized: "Amp couldn't list its threads: \($0)") }
                        ?? String(localized: "Amp couldn't list its threads (exit status \(status))."))
            }
        }
        let json = Data(section.output.joined(separator: [UInt8(ascii: "\n")]))
        guard let threads = try? JSONDecoder().decode([AmpListedThread].self, from: json) else {
            throw ResumeFailure(message: String(localized: "Amp listed its threads in a form Heeler can't read."))
        }
        let since = Date(timeIntervalSince1970: TimeInterval(cutoff))
        return threads.compactMap { thread in
            guard let id = AmpChatConnection.threadID(thread.id), let modified = thread.modified, modified >= since
            else { return nil }
            let title = thread.title?.trimmingCharacters(in: .whitespacesAndNewlines)
            return ListedConversation(
                conversation: ResumableConversation(
                    program: .amp, sessionID: id, title: title?.isEmpty == false ? title : nil,
                    directory: thread.directory, modified: modified),
                root: section.root)
        }
    }

    private struct AmpListedThread: Decodable {
        let id: String
        let title: String?
        let updated: String?
        let tree: String?

        var modified: Date? {
            guard let updated else { return nil }
            let precise = ISO8601DateFormatter()
            precise.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
            return precise.date(from: updated) ?? ISO8601DateFormatter().date(from: updated)
        }

        var directory: String? {
            guard let tree, let url = URL(string: tree), url.isFileURL else { return nil }
            return HostConversationReader.startDirectory(url.path)
        }
    }

    private func agyTitle(_ id: String, in root: String) async -> String? {
        guard case .titled(_, _, let title)? = try? await AgyAnnotationTitle.readAnnotation(in: root, rootID: id, files: files)
        else { return nil }
        return title
    }
}

private extension ResumableProgram {
    var scanProgram: HostConversationScan.Program? {
        switch self {
        case .claude: .claude
        case .codex: .codex
        case .agy: .agy
        case .pi: .pi
        case .omp: .omp
        case .grok: .grok
        case .droid: .droid
        case .amp: .amp
        case .opencode, .devin: nil
        }
    }
}
