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

package struct ConversationPageCursor: Hashable, Sendable {
    package let modified: UInt32
    package let key: String
    package let loadedCount: Int
    package let modifiedMilliseconds: Int64?

    package init(
        modified: UInt32,
        key: String,
        loadedCount: Int = 0,
        modifiedMilliseconds: Int64? = nil
    ) {
        self.modified = modified
        self.key = key
        self.loadedCount = loadedCount
        self.modifiedMilliseconds = modifiedMilliseconds
    }
}

package struct ConversationPage: Equatable, Sendable {
    package var conversations: [ListedConversation]
    package var hasMore: Bool
    package var nextCursor: ConversationPageCursor?

    package init(
        conversations: [ListedConversation],
        hasMore: Bool = false,
        nextCursor: ConversationPageCursor? = nil
    ) {
        self.conversations = conversations
        self.hasMore = hasMore
        self.nextCursor = nextCursor
    }
}

package struct HostConversationReader: Sendable {
    private static let log = Logger(subsystem: "dev.bybee.heeler", category: "ResumeConversation")

    package static let limit = 20
    package static let ampMaxLimit = 200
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

    private struct SectionPage {
        var conversations: [ListedConversation]
        var hasMore = false
        var nextCursor: ConversationPageCursor?
    }

    package let files: ChatHostFiles

    package func scannedConversations(
        of programs: [ResumableProgram],
        after cursors: [ResumableProgram: ConversationPageCursor] = [:]
    ) async -> [ResumableProgram: Result<ConversationPage, any Error>] {
        let programs = programs.filter { $0.scanProgram != nil }
        guard let scan = files.scanConversations, !programs.isEmpty else { return [:] }
        let cutoff = Self.cutoff(Date())
        var roots: [ResumableProgram: [String]] = [:]
        var scanCursors: [HostConversationScan.Program: HostConversationScan.Cursor] = [:]
        for program in programs {
            if let scanProgram = program.scanProgram, scanProgram != .amp, let cursor = cursors[program] {
                scanCursors[scanProgram] = HostConversationScan.Cursor(modified: cursor.modified, key: cursor.key)
            }
        }
        let ampLimit: Int? = programs.contains(.amp)
            ? min((cursors[.amp]?.loadedCount ?? 0) + Self.limit + 1, Self.ampMaxLimit)
            : nil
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
                    windowDays: Self.windowDays, transcriptLimit: Self.limit, headBudget: Self.headReadBudget,
                    claudeHeadBytes: Self.claudeHeadBytes, claudeTailBytes: Self.claudeTailBytes,
                    codexHeadBytes: CodexRolloutHead.byteLimit, codexIndexTailBytes: Self.codexIndexTailBytes,
                    agyHeadBytes: Self.agyHeadBytes, piHeadBytes: Self.piHeadBytes,
                    grokSummaryBytes: GrokSessionSummary.byteLimit, droidHeadBytes: DroidSessionStart.byteLimit,
                    annotationBytes: AgyAnnotation.maximumAnnotationBytes,
                    nonce: HostConversationScan.makeNonce(),
                    cursors: scanCursors,
                    cutoff: cutoff,
                    ampLimit: ampLimit))
        } catch {
            if !Task.isCancelled {
                Self.log.notice("Conversation scan failed, reading over SFTP: \(String(describing: error), privacy: .private)")
            }
            return [:]
        }
        var results: [ResumableProgram: Result<ConversationPage, any Error>] = [:]
        for program in programs {
            guard let scanProgram = program.scanProgram, let sections = listing[scanProgram] else { continue }
            let before = cursors[program]
            var pages: [SectionPage] = []
            var failure: (any Error)?
            for (index, section) in sections.enumerated() {
                let account = index == 0 ? nil : section.root
                switch program {
                case .claude: pages.append(claude(scanned: section, account: account, since: cutoff, before: before))
                case .codex: pages.append(codex(scanned: section, account: account, since: cutoff, before: before))
                case .agy: pages.append(agy(scanned: section, account: account, since: cutoff, before: before))
                case .pi, .omp: pages.append(piFamily(program, scanned: section, account: account, since: cutoff, before: before))
                case .grok: pages.append(grok(scanned: section, account: account, since: cutoff, before: before))
                case .droid: pages.append(droid(scanned: section, account: account, since: cutoff, before: before))
                case .amp:
                    do {
                        pages.append(
                            try Self.ampThreads(
                                scanned: section, since: cutoff, before: before,
                                requestedLimit: ampLimit ?? Self.limit + 1))
                    } catch {
                        failure = failure ?? error
                    }
                case .opencode, .devin: break
                }
            }
            let hasFound = pages.contains { !$0.conversations.isEmpty }
            if !hasFound, let failure {
                results[program] = .failure(failure)
                continue
            }
            if !hasFound, !pages.contains(where: \.hasMore), sections.contains(where: \.isUnreadable) { continue }
            results[program] = .success(Self.merge(pages, previous: before))
        }
        return results
    }

    package func conversations(
        of program: ResumableProgram,
        after before: ConversationPageCursor? = nil
    ) async throws -> ConversationPage {
        let home = try await files.home()
        let roots = try await files.configRoots(
            for: program.agentKind, defaultRoot: RemoteFilePath.join(home, Self.defaultRoot(of: program)))
        let today = Date()
        let cutoff = Self.cutoff(today)
        var pages: [SectionPage] = []
        var refusal: (any Error)?
        for (index, root) in roots.enumerated() {
            let account = index == 0 ? nil : root
            do {
                switch program {
                case .claude: pages.append(try await claude(in: root, account: account, since: cutoff, before: before))
                case .codex: pages.append(try await codex(in: root, account: account, since: cutoff, today: today, before: before))
                case .agy: pages.append(try await agy(in: root, account: account, since: cutoff, before: before))
                case .pi, .omp: pages.append(try await piFamily(program, in: root, account: account, since: cutoff, before: before))
                case .grok: pages.append(try await grok(in: root, account: account, since: cutoff, before: before))
                case .droid: pages.append(try await droid(in: root, account: account, since: cutoff, before: before))
                case .opencode: pages.append(try await openCode(root: root, since: cutoff, before: before))
                case .devin: pages.append(try await devin(in: root, since: cutoff, before: before))
                case .amp: throw ResumeFailure(message: Self.ampUnlisted)
                }
            } catch TransportError.hostFileUnreadable(let status) {
                refusal = refusal ?? TransportError.hostFileUnreadable(status: status)
            }
        }
        if !pages.contains(where: { !$0.conversations.isEmpty || $0.hasMore }), let refusal { throw refusal }
        return Self.merge(pages, previous: before)
    }

    private static func isNewer(_ lhs: ListedConversation, than rhs: ListedConversation) -> Bool {
        let leftTime = lhs.conversation.modified ?? .distantPast
        let rightTime = rhs.conversation.modified ?? .distantPast
        if leftTime != rightTime { return leftTime > rightTime }
        return lhs.conversation.sessionID > rhs.conversation.sessionID
    }

    private static func isNewerCursor(_ lhs: ConversationPageCursor, than rhs: ConversationPageCursor) -> Bool {
        if let leftMs = lhs.modifiedMilliseconds, let rightMs = rhs.modifiedMilliseconds, leftMs != rightMs {
            return leftMs > rightMs
        }
        if lhs.modified != rhs.modified { return lhs.modified > rhs.modified }
        return lhs.key.lowercased() > rhs.key.lowercased()
    }

    private static func isOlder(modified: UInt32, key: String, than cursor: ConversationPageCursor) -> Bool {
        if modified != cursor.modified { return modified < cursor.modified }
        return key.lowercased() < cursor.key.lowercased()
    }

    private static func isOlder(modifiedMilliseconds: Int64, key: String, than cursor: ConversationPageCursor) -> Bool {
        let cursorMs = cursor.modifiedMilliseconds ?? Int64(cursor.modified) * 1000
        if modifiedMilliseconds != cursorMs { return modifiedMilliseconds < cursorMs }
        return key.lowercased() < cursor.key.lowercased()
    }

    private static func cursor(for listed: ListedConversation, preservingMilliseconds: Bool = false) -> ConversationPageCursor? {
        guard let modified = listed.conversation.modified else { return nil }
        let seconds = UInt32(clamping: Int(modified.timeIntervalSince1970))
        let milliseconds = preservingMilliseconds ? Int64((modified.timeIntervalSince1970 * 1000).rounded()) : nil
        return ConversationPageCursor(
            modified: seconds, key: listed.conversation.sessionID, modifiedMilliseconds: milliseconds)
    }

    private static func merge(_ pages: [SectionPage], previous: ConversationPageCursor?) -> ConversationPage {
        var seen: Set<ListedConversation.ID> = []
        let unique = pages.flatMap(\.conversations)
            .sorted(by: isNewer)
            .filter { seen.insert($0.id).inserted }
        let selected = Array(unique.prefix(limit))
        let overflowed = unique.count > limit
        let anyHasMore = pages.contains(where: \.hasMore)
        guard overflowed || anyHasMore else {
            return ConversationPage(conversations: selected, hasMore: false, nextCursor: nil)
        }
        let nextCursor: ConversationPageCursor?
        if pages.count == 1, !overflowed, let explicit = pages[0].nextCursor {
            nextCursor = explicit
        } else if selected.count == limit, let last = selected.last {
            let usesMilliseconds = pages.contains { $0.nextCursor?.modifiedMilliseconds != nil }
            nextCursor = cursor(for: last, preservingMilliseconds: usesMilliseconds)
        } else {
            nextCursor = pages.compactMap { $0.hasMore ? $0.nextCursor : nil }.sorted(by: isNewerCursor).first
        }
        guard let nextCursor, nextCursor != previous else {
            return ConversationPage(conversations: selected, hasMore: false, nextCursor: nil)
        }
        return ConversationPage(conversations: selected, hasMore: true, nextCursor: nextCursor)
    }

    private static func cutoff(_ today: Date) -> UInt32 {
        UInt32(clamping: Int(today.timeIntervalSince1970) - windowDays * 86_400)
    }

    private func claude(
        scanned section: HostConversationScan.Section, account: String?, since cutoff: UInt32,
        before: ConversationPageCursor?
    ) -> SectionPage {
        var found: [ListedConversation] = []
        var hasExtra = false
        var lastScanned: ConversationPageCursor?
        for entry in section.entries where entry.modified >= cutoff {
            guard entry.name.hasSuffix(".jsonl") else { continue }
            let stem = String(entry.name.dropLast(".jsonl".count))
            let key = ConversationReference.canonicalUUID(stem) ?? stem.lowercased()
            if let before, !Self.isOlder(modified: entry.modified, key: key, than: before) { continue }
            lastScanned = ConversationPageCursor(modified: entry.modified, key: key)
            guard let session = ConversationReference.canonicalUUID(stem) else { continue }
            var facts = ClaudeFacts()
            for line in entry.lines { facts.fold(ChatLine(offset: 0, data: line)) }
            guard facts.sawRecord else { continue }
            if found.count >= Self.limit {
                hasExtra = true
                break
            }
            found.append(
                ListedConversation(
                    conversation: ResumableConversation(
                        program: .claude, sessionID: session, title: facts.title,
                        directory: Self.startDirectory(facts.relocated ?? facts.directory),
                        modified: Self.date(entry.modified), accountDirectory: account),
                    root: section.root))
        }
        let hasMore = hasExtra || section.hasMore
        let nextCursor: ConversationPageCursor? =
            if hasMore {
                found.count >= Self.limit ? found.last.flatMap { Self.cursor(for: $0) } : lastScanned
            } else {
                nil
            }
        return SectionPage(conversations: found, hasMore: hasMore && nextCursor != nil, nextCursor: nextCursor)
    }

    private func codex(
        scanned section: HostConversationScan.Section, account: String?, since cutoff: UInt32,
        before: ConversationPageCursor?
    ) -> SectionPage {
        var found: [ListedConversation] = []
        var threads: Set<String> = []
        var hasExtra = false
        var lastScanned: ConversationPageCursor?
        for entry in section.entries where entry.modified >= cutoff {
            guard let name = CodexRolloutFileName(fileName: entry.name), !name.isCompressed else { continue }
            let thread = ConversationReference.canonicalUUID(name.threadID) ?? name.threadID.lowercased()
            if let before, !Self.isOlder(modified: entry.modified, key: thread, than: before) { continue }
            guard threads.insert(thread).inserted else { continue }
            lastScanned = ConversationPageCursor(modified: entry.modified, key: thread)
            guard let line = entry.lines.first, let head = CodexRolloutHead.decode(firstLine: line, of: name),
                head.isRoot
            else { continue }
            if found.count >= Self.limit {
                hasExtra = true
                break
            }
            found.append(
                ListedConversation(
                    conversation: ResumableConversation(
                        program: .codex, sessionID: head.threadID, title: nil,
                        directory: Self.startDirectory(head.cwd), modified: Self.date(entry.modified),
                        accountDirectory: account),
                    root: section.root))
        }
        let names = Self.codexThreadNames(in: section.indexLines.map { ChatLine(offset: 0, data: $0) })
        let titled = found.map { row in
            var row = row
            row.conversation.title = names[row.conversation.sessionID]
            return row
        }
        let hasMore = hasExtra || section.hasMore
        let nextCursor: ConversationPageCursor? =
            if hasMore {
                titled.count >= Self.limit ? titled.last.flatMap { Self.cursor(for: $0) } : lastScanned
            } else {
                nil
            }
        return SectionPage(conversations: titled, hasMore: hasMore && nextCursor != nil, nextCursor: nextCursor)
    }

    private func agy(
        scanned section: HostConversationScan.Section, account: String?, since cutoff: UInt32,
        before: ConversationPageCursor?
    ) -> SectionPage {
        var found: [ListedConversation] = []
        var hasExtra = false
        var lastScanned: ConversationPageCursor?
        for entry in section.entries where entry.modified >= cutoff {
            let key = ConversationReference.canonicalUUID(entry.name) ?? entry.name.lowercased()
            if let before, !Self.isOlder(modified: entry.modified, key: key, than: before) { continue }
            lastScanned = ConversationPageCursor(modified: entry.modified, key: key)
            guard entry.hasTranscript, let id = ConversationReference.canonicalUUID(entry.name),
                AgyTranscriptLocator.parentSessionID(
                    inHead: Data(entry.lines.joined(separator: [UInt8(ascii: "\n")]))) == nil
            else { continue }
            if found.count >= Self.limit {
                hasExtra = true
                break
            }
            let title: String? =
                if case .contents(let data) = entry.annotation { AgyAnnotation.parseTitle(data) } else { nil }
            found.append(
                ListedConversation(
                    conversation: ResumableConversation(
                        program: .agy, sessionID: id, title: title, directory: nil,
                        modified: Self.date(entry.modified), accountDirectory: account),
                    root: section.root))
        }
        let hasMore = hasExtra || section.hasMore
        let nextCursor: ConversationPageCursor? =
            if hasMore {
                found.count >= Self.limit ? found.last.flatMap { Self.cursor(for: $0) } : lastScanned
            } else {
                nil
            }
        return SectionPage(conversations: found, hasMore: hasMore && nextCursor != nil, nextCursor: nextCursor)
    }

    private func piFamily(
        _ program: ResumableProgram, scanned section: HostConversationScan.Section, account: String?,
        since cutoff: UInt32, before: ConversationPageCursor?
    ) -> SectionPage {
        let sessions = RemoteFilePath.join(section.root, "sessions")
        var found: [ListedConversation] = []
        var hasExtra = false
        var lastScanned: ConversationPageCursor?
        for entry in section.entries where entry.modified >= cutoff {
            let key = ConversationReference.piSession(inFileName: entry.name) ?? entry.name.lowercased()
            if let before, !Self.isOlder(modified: entry.modified, key: key, than: before) { continue }
            lastScanned = ConversationPageCursor(modified: entry.modified, key: key)
            guard
                let conversation = Self.piFamilyConversation(
                    program, fileName: entry.name, head: PiSessionHead(lines: entry.lines),
                    modified: entry.modified, account: account)
            else { continue }
            if found.count >= Self.limit {
                hasExtra = true
                break
            }
            found.append(ListedConversation(conversation: conversation, root: sessions))
        }
        let hasMore = hasExtra || section.hasMore
        let nextCursor: ConversationPageCursor? =
            if hasMore {
                found.count >= Self.limit ? found.last.flatMap { Self.cursor(for: $0) } : lastScanned
            } else {
                nil
            }
        return SectionPage(conversations: found, hasMore: hasMore && nextCursor != nil, nextCursor: nextCursor)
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

    private func claude(
        in root: String, account: String?, since cutoff: UInt32, before: ConversationPageCursor?
    ) async throws -> SectionPage {
        let projects = RemoteFilePath.join(root, "projects")
        guard
            let listing = try await files.list(
                RemoteFileListingRequest(
                    directory: projects, kinds: [.directory, .symlink],
                    maximumEntries: ChatHostFiles.listingEntryCap, maximumScanned: ChatHostFiles.listingScanCap,
                    sortOrder: .newestModifiedFirst))
        else { return SectionPage(conversations: []) }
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
            .filter { transcript in
                let modified = transcript.modified ?? 0
                guard modified >= cutoff else { return false }
                if let before { return Self.isOlder(modified: modified, key: transcript.sessionID, than: before) }
                return true
            }
            .sorted {
                let left = $0.modified ?? 0
                let right = $1.modified ?? 0
                if left != right { return left > right }
                return $0.sessionID > $1.sessionID
            }
        var found: [ListedConversation] = []
        var hasMore = false
        for (index, transcript) in recent.enumerated() {
            guard let facts = try await claudeFacts(at: transcript.path) else { continue }
            found.append(
                ListedConversation(
                    conversation: ResumableConversation(
                        program: .claude, sessionID: transcript.sessionID, title: facts.title,
                        directory: Self.startDirectory(facts.relocated ?? facts.directory),
                        modified: Self.date(transcript.modified), accountDirectory: account),
                    root: root))
            if found.count >= Self.limit {
                hasMore = index + 1 < recent.count
                break
            }
        }
        let nextCursor = hasMore ? found.last.flatMap { Self.cursor(for: $0) } : nil
        return SectionPage(conversations: found, hasMore: hasMore && nextCursor != nil, nextCursor: nextCursor)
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
        in root: String, account: String?, since cutoff: UInt32, today: Date, before: ConversationPageCursor?
    ) async throws -> SectionPage {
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
                let thread = ConversationReference.canonicalUUID(rollout.segment.name.threadID) ?? rollout.segment.name.threadID.lowercased()
                if (newestByThread[thread]?.modified ?? 0) <= (rollout.modified ?? 0) {
                    newestByThread[thread] = rollout
                }
            }
        }
        let recent = newestByThread
            .filter { thread, rollout in
                if let before { return Self.isOlder(modified: rollout.modified ?? 0, key: thread, than: before) }
                return true
            }
            .sorted {
                let left = $0.value.modified ?? 0
                let right = $1.value.modified ?? 0
                if left != right { return left > right }
                return $0.key > $1.key
            }
        var found: [ListedConversation] = []
        var budget = Self.headReadBudget
        var hasMore = false
        var lastScanned: ConversationPageCursor?
        for (index, item) in recent.enumerated() {
            guard budget > 0 else {
                hasMore = true
                break
            }
            budget -= 1
            let rollout = item.value
            lastScanned = ConversationPageCursor(modified: rollout.modified ?? 0, key: item.key)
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
            if found.count >= Self.limit {
                hasMore = index + 1 < recent.count
                break
            }
        }
        let nextCursor: ConversationPageCursor? =
            if hasMore {
                found.count >= Self.limit ? found.last.flatMap { Self.cursor(for: $0) } : lastScanned
            } else {
                nil
            }
        guard !found.isEmpty else {
            return SectionPage(conversations: [], hasMore: hasMore && nextCursor != nil, nextCursor: nextCursor)
        }
        let names = (try? await codexThreadNames(in: root)) ?? [:]
        let titled = found.map { row in
            var row = row
            row.conversation.title = names[row.conversation.sessionID]
            return row
        }
        return SectionPage(conversations: titled, hasMore: hasMore && nextCursor != nil, nextCursor: nextCursor)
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

    private func agy(
        in root: String, account: String?, since cutoff: UInt32, before: ConversationPageCursor?
    ) async throws -> SectionPage {
        guard
            let entries = try await files.listUUIDNamed(
                RemoteFileListingRequest(
                    directory: RemoteFilePath.join(root, "conversations"), kinds: [.regular],
                    nameSuffixes: [".db", ".db-wal"], sortOrder: .newestModifiedFirst))
        else { return SectionPage(conversations: []) }
        var latest: [String: UInt32] = [:]
        for entry in entries {
            guard let id = ConversationReference.canonicalUUID(String(entry.name.prefix { $0 != "." })) else { continue }
            latest[id] = max(latest[id] ?? 0, entry.status.modificationTime ?? 0)
        }
        let recent = latest
            .filter { id, modified in
                guard modified >= cutoff else { return false }
                if let before { return Self.isOlder(modified: modified, key: id, than: before) }
                return true
            }
            .sorted {
                if $0.value != $1.value { return $0.value > $1.value }
                return $0.key > $1.key
            }
        var found: [ListedConversation] = []
        var budget = Self.headReadBudget
        var hasMore = false
        var lastScanned: ConversationPageCursor?
        for (index, item) in recent.enumerated() {
            guard budget > 0 else {
                hasMore = true
                break
            }
            budget -= 1
            let (id, modified) = item
            lastScanned = ConversationPageCursor(modified: modified, key: id)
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
            if found.count >= Self.limit {
                hasMore = index + 1 < recent.count
                break
            }
        }
        let nextCursor: ConversationPageCursor? =
            if hasMore {
                found.count >= Self.limit ? found.last.flatMap { Self.cursor(for: $0) } : lastScanned
            } else {
                nil
            }
        return SectionPage(conversations: found, hasMore: hasMore && nextCursor != nil, nextCursor: nextCursor)
    }

    private func piFamily(
        _ program: ResumableProgram, in root: String, account: String?, since cutoff: UInt32,
        before: ConversationPageCursor?
    ) async throws -> SectionPage {
        let sessions = RemoteFilePath.join(root, "sessions")
        guard
            let listing = try await files.list(
                RemoteFileListingRequest(
                    directory: sessions, kinds: [.directory, .symlink],
                    maximumEntries: ChatHostFiles.listingEntryCap, maximumScanned: ChatHostFiles.listingScanCap,
                    sortOrder: .newestModifiedFirst))
        else { return SectionPage(conversations: []) }
        let folders = listing.entries
            .sorted { ($0.status.modificationTime ?? 0) > ($1.status.modificationTime ?? 0) }
            .prefix(Self.projectFolderLimit)
        var transcripts: [(path: String, name: String, sessionID: String, modified: UInt32)] = []
        for folder in folders {
            let directory = RemoteFilePath.join(sessions, folder.name)
            let entries = try await files.list(
                RemoteFileListingRequest(directory: directory, kinds: [.regular], nameSuffixes: [".jsonl"]))
            for entry in entries?.entries ?? [] where (entry.status.size ?? 0) > 0 {
                guard let modified = entry.status.modificationTime, modified >= cutoff,
                    let sessionID = ConversationReference.piSession(inFileName: entry.name)
                else { continue }
                if let before, !Self.isOlder(modified: modified, key: sessionID, than: before) { continue }
                transcripts.append((RemoteFilePath.join(directory, entry.name), entry.name, sessionID, modified))
            }
        }
        let recent = transcripts.sorted {
            if $0.modified != $1.modified { return $0.modified > $1.modified }
            return $0.sessionID > $1.sessionID
        }
        var found: [ListedConversation] = []
        var hasMore = false
        for (index, transcript) in recent.enumerated() {
            guard RemoteFilePath.isAcceptable(transcript.path) else { continue }
            let head = try await files.read(
                RemoteFileRange(path: transcript.path, offset: 0, maxBytes: Self.piHeadBytes))
            guard
                let conversation = Self.piFamilyConversation(
                    program, fileName: transcript.name, head: PiSessionHead(inHead: head.data),
                    modified: transcript.modified, account: account)
            else { continue }
            found.append(ListedConversation(conversation: conversation, root: sessions))
            if found.count >= Self.limit {
                hasMore = index + 1 < recent.count
                break
            }
        }
        let nextCursor = hasMore ? found.last.flatMap { Self.cursor(for: $0) } : nil
        return SectionPage(conversations: found, hasMore: hasMore && nextCursor != nil, nextCursor: nextCursor)
    }

    private func grok(
        scanned section: HostConversationScan.Section, account: String?, since cutoff: UInt32,
        before: ConversationPageCursor?
    ) -> SectionPage {
        var found: [ListedConversation] = []
        var hasExtra = false
        var lastScanned: ConversationPageCursor?
        for entry in section.entries where entry.modified >= cutoff {
            let key = entry.name.lowercased()
            if let before, !Self.isOlder(modified: entry.modified, key: key, than: before) { continue }
            lastScanned = ConversationPageCursor(modified: entry.modified, key: key)
            guard let line = entry.lines.first,
                let conversation = Self.grokConversation(line, id: entry.name, modified: entry.modified, account: account)
            else { continue }
            if found.count >= Self.limit {
                hasExtra = true
                break
            }
            found.append(ListedConversation(conversation: conversation, root: section.root))
        }
        let hasMore = hasExtra || section.hasMore
        let nextCursor: ConversationPageCursor? =
            if hasMore {
                found.count >= Self.limit ? found.last.flatMap { Self.cursor(for: $0) } : lastScanned
            } else {
                nil
            }
        return SectionPage(conversations: found, hasMore: hasMore && nextCursor != nil, nextCursor: nextCursor)
    }

    private func grok(
        in root: String, account: String?, since cutoff: UInt32, before: ConversationPageCursor?
    ) async throws -> SectionPage {
        let sessions = RemoteFilePath.join(root, "sessions")
        let stores = GrokStoreLocator.sessions(inHome: root)
        let storeEntries = try await files.grokStoreFolders(inHome: root)
        let listing = try await files.list(
            RemoteFileListingRequest(
                directory: sessions, kinds: [.directory, .symlink],
                maximumEntries: ChatHostFiles.listingEntryCap, maximumScanned: ChatHostFiles.listingScanCap,
                sortOrder: .newestModifiedFirst))
        let groups = (listing?.entries ?? [])
            .sorted { ($0.status.modificationTime ?? 0) > ($1.status.modificationTime ?? 0) }
            .prefix(Self.projectFolderLimit)
        var folders: [(path: String, id: String, modified: UInt32, isStore: Bool)] = []
        func add(_ entry: RemoteFileEntry, id: String, in directory: String, isStore: Bool) {
            guard let modified = entry.status.modificationTime, modified >= cutoff else { return }
            if let before, !Self.isOlder(modified: modified, key: id, than: before) { return }
            folders.append((RemoteFilePath.join(directory, entry.name), id, modified, isStore))
        }
        for (id, entry) in storeEntries { add(entry, id: id, in: stores, isStore: true) }
        for group in groups {
            let directory = RemoteFilePath.join(sessions, group.name)
            let entries = try await files.list(RemoteFileListingRequest(directory: directory, kinds: [.directory]))
            for entry in entries?.entries ?? [] {
                guard let id = ConversationReference.lowercaseUUID(entry.name), storeEntries[id] == nil else { continue }
                add(entry, id: id, in: directory, isStore: false)
            }
        }
        let recent = folders.sorted {
            if $0.modified != $1.modified { return $0.modified > $1.modified }
            return $0.id > $1.id
        }
        var found: [ListedConversation] = []
        var budget = Self.headReadBudget
        var hasMore = false
        var lastScanned: ConversationPageCursor?
        for (index, folder) in recent.enumerated() {
            guard budget > 0 else {
                hasMore = true
                break
            }
            budget -= 1
            lastScanned = ConversationPageCursor(modified: folder.modified, key: folder.id)
            let conversation: ResumableConversation?
            if folder.isStore {
                conversation = try await GrokStoreSummary.readListed(folder: folder.path, files: files).flatMap {
                    Self.grokConversation($0, id: folder.id, modified: folder.modified, account: account)
                }
            } else {
                let path = RemoteFilePath.join(folder.path, GrokSessionSummary.fileName)
                guard RemoteFilePath.isAcceptable(path) else { continue }
                let head = try await files.read(
                    RemoteFileRange(path: path, offset: 0, maxBytes: GrokSessionSummary.byteLimit))
                guard let length = head.length, length <= UInt64(GrokSessionSummary.byteLimit) else { continue }
                conversation = Self.grokConversation(
                    head.data, id: folder.id, modified: folder.modified, account: account)
            }
            guard let conversation else { continue }
            found.append(ListedConversation(conversation: conversation, root: root))
            if found.count >= Self.limit {
                hasMore = index + 1 < recent.count
                break
            }
        }
        let nextCursor: ConversationPageCursor? =
            if hasMore {
                found.count >= Self.limit ? found.last.flatMap { Self.cursor(for: $0) } : lastScanned
            } else {
                nil
            }
        return SectionPage(conversations: found, hasMore: hasMore && nextCursor != nil, nextCursor: nextCursor)
    }

    private static func grokConversation(
        _ data: Data, id: String, modified: UInt32, account: String?
    ) -> ResumableConversation? {
        guard let summary = GrokSessionSummary(data) else {
            return GrokStoreSummary(data).flatMap { grokConversation($0, id: id, modified: modified, account: account) }
        }
        guard summary.isListed, summary.id == id else { return nil }
        return ResumableConversation(
            program: .grok, sessionID: id, title: summary.title, directory: startDirectory(summary.directory),
            modified: date(modified), accountDirectory: account)
    }

    private static func grokConversation(
        _ summary: GrokStoreSummary, id: String, modified: UInt32, account: String?
    ) -> ResumableConversation? {
        guard !summary.isArchived, summary.id == id else { return nil }
        return ResumableConversation(
            program: .grok, sessionID: id, title: summary.title, directory: startDirectory(summary.directory),
            modified: date(modified), accountDirectory: account)
    }

    private func droid(
        scanned section: HostConversationScan.Section, account: String?, since cutoff: UInt32,
        before: ConversationPageCursor?
    ) -> SectionPage {
        let sessions = RemoteFilePath.join(section.root, "sessions")
        var found: [ListedConversation] = []
        var hasExtra = false
        var lastScanned: ConversationPageCursor?
        for entry in section.entries where entry.modified >= cutoff {
            let stem = entry.name.hasSuffix(".jsonl") ? String(entry.name.dropLast(".jsonl".count)) : entry.name
            let key = ConversationReference.canonicalUUID(stem) ?? stem.lowercased()
            if let before, !Self.isOlder(modified: entry.modified, key: key, than: before) { continue }
            lastScanned = ConversationPageCursor(modified: entry.modified, key: key)
            guard let folder = entry.folder, let line = entry.lines.first,
                let conversation = Self.droidConversation(
                    fileName: entry.name, start: DroidSessionStart(firstLine: line), modified: entry.modified,
                    account: account)
            else { continue }
            if found.count >= Self.limit {
                hasExtra = true
                break
            }
            found.append(ListedConversation(conversation: conversation, root: RemoteFilePath.join(sessions, folder)))
        }
        let hasMore = hasExtra || section.hasMore
        let nextCursor: ConversationPageCursor? =
            if hasMore {
                found.count >= Self.limit ? found.last.flatMap { Self.cursor(for: $0) } : lastScanned
            } else {
                nil
            }
        return SectionPage(conversations: found, hasMore: hasMore && nextCursor != nil, nextCursor: nextCursor)
    }

    private func droid(
        in root: String, account: String?, since cutoff: UInt32, before: ConversationPageCursor?
    ) async throws -> SectionPage {
        let sessions = RemoteFilePath.join(root, "sessions")
        guard
            let listing = try await files.list(
                RemoteFileListingRequest(
                    directory: sessions, kinds: [.directory, .symlink],
                    maximumEntries: ChatHostFiles.listingEntryCap, maximumScanned: ChatHostFiles.listingScanCap,
                    sortOrder: .newestModifiedFirst))
        else { return SectionPage(conversations: []) }
        let folders = listing.entries
            .filter { $0.name.hasPrefix("-") }
            .sorted { ($0.status.modificationTime ?? 0) > ($1.status.modificationTime ?? 0) }
            .prefix(Self.projectFolderLimit)
        var transcripts: [(folder: String, name: String, sessionID: String, modified: UInt32)] = []
        for folder in folders {
            let directory = RemoteFilePath.join(sessions, folder.name)
            let entries = try await files.list(
                RemoteFileListingRequest(directory: directory, kinds: [.regular], nameSuffixes: [".jsonl"]))
            for entry in entries?.entries ?? [] where (entry.status.size ?? 0) > 0 {
                guard let modified = entry.status.modificationTime, modified >= cutoff,
                    let sessionID = ConversationReference.canonicalUUID(String(entry.name.dropLast(".jsonl".count)))
                else { continue }
                if let before, !Self.isOlder(modified: modified, key: sessionID, than: before) { continue }
                transcripts.append((directory, entry.name, sessionID, modified))
            }
        }
        let recent = transcripts.sorted {
            if $0.modified != $1.modified { return $0.modified > $1.modified }
            return $0.sessionID > $1.sessionID
        }
        var found: [ListedConversation] = []
        var budget = Self.headReadBudget
        var hasMore = false
        var lastScanned: ConversationPageCursor?
        for (index, transcript) in recent.enumerated() {
            guard budget > 0 else {
                hasMore = true
                break
            }
            budget -= 1
            lastScanned = ConversationPageCursor(modified: transcript.modified, key: transcript.sessionID)
            let path = RemoteFilePath.join(transcript.folder, transcript.name)
            guard RemoteFilePath.isAcceptable(path) else { continue }
            let head = try await files.read(RemoteFileRange(path: path, offset: 0, maxBytes: DroidSessionStart.byteLimit))
            guard DroidSessionStart.mayHoldPrompt(head.data),
                let conversation = Self.droidConversation(
                    fileName: transcript.name, start: DroidSessionStart(firstLine: head.data),
                    modified: transcript.modified, account: account)
            else { continue }
            found.append(ListedConversation(conversation: conversation, root: transcript.folder))
            if found.count >= Self.limit {
                hasMore = index + 1 < recent.count
                break
            }
        }
        let nextCursor: ConversationPageCursor? =
            if hasMore {
                found.count >= Self.limit ? found.last.flatMap { Self.cursor(for: $0) } : lastScanned
            } else {
                nil
            }
        return SectionPage(conversations: found, hasMore: hasMore && nextCursor != nil, nextCursor: nextCursor)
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

    private func openCode(
        root: String, since cutoff: UInt32, before: ConversationPageCursor?
    ) async throws -> SectionPage {
        guard let query = files.queryOpenCode else {
            throw TransportError.hostFeatureUnavailable(feature: String(localized: "OpenCode Chat"))
        }
        let cursor = before.map {
            OpenCodeSessionCursor(updated: $0.modifiedMilliseconds ?? Int64($0.modified) * 1000, id: $0.key)
        }
        var tables = OpenCodeQuery.Tables.v2
        while true {
            let request = OpenCodeQuery(
                session: nil,
                kind: .savedSessions(since: Int64(cutoff) * 1000, before: cursor, limit: Self.limit + 1),
                tables: tables, readsClosedStore: true)
            switch try await query(request) {
            case .records(let records):
                let raw = records.recentSessions
                let truncated = raw.count > Self.limit
                var found: [ListedConversation] = []
                var lastRow: OpenCodeRecentSession?
                for row in raw.prefix(Self.limit) {
                    lastRow = row
                    guard let session = OpenCodeSessionID(row.id) else { continue }
                    let title = row.title?.trimmingCharacters(in: .whitespacesAndNewlines)
                    found.append(
                        ListedConversation(
                            conversation: ResumableConversation(
                                program: .opencode, sessionID: session.rawValue,
                                title: title?.isEmpty == false ? title : nil,
                                directory: Self.startDirectory(row.directory),
                                modified: Date(timeIntervalSince1970: TimeInterval(row.updated) / 1000)),
                            root: root))
                }
                let nextCursor: ConversationPageCursor? =
                    if truncated, let lastRow {
                        ConversationPageCursor(
                            modified: UInt32(clamping: lastRow.updated / 1000),
                            key: lastRow.id,
                            modifiedMilliseconds: lastRow.updated)
                    } else {
                        nil
                    }
                return SectionPage(conversations: found, hasMore: truncated && nextCursor != nil, nextCursor: nextCursor)
            case .unavailable(.olderOpenCode) where tables == .v2:
                tables = .v1
            case .unavailable(.noStore):
                return SectionPage(conversations: [])
            case .unavailable(let problem):
                throw OpenCodeRecordSource.unavailable(problem)
            case .unchanged, .sessionMissing, .sessionParts:
                return SectionPage(conversations: [])
            }
        }
    }

    private func devin(
        in root: String, since cutoff: UInt32, before: ConversationPageCursor?
    ) async throws -> SectionPage {
        guard let query = files.queryDevin else {
            throw TransportError.hostFeatureUnavailable(feature: String(localized: "Devin Chat"))
        }
        let page = try await query(
            .listing(
                root: root, since: Int(cutoff), limit: Self.limit + 1,
                beforeUpdated: before.map { Int($0.modified) }, beforeID: before?.key))
        let raw = page.sessions ?? []
        let truncated = raw.count > Self.limit
        var found: [ListedConversation] = []
        var lastRow: DevinSessionPage.ListedSession?
        for row in raw.prefix(Self.limit) {
            lastRow = row
            guard let session = DevinSession.id(row.id) else { continue }
            let title = row.title?.trimmingCharacters(in: .whitespacesAndNewlines)
            found.append(
                ListedConversation(
                    conversation: ResumableConversation(
                        program: .devin, sessionID: session, title: title?.isEmpty == false ? title : nil,
                        directory: Self.startDirectory(row.directory), modified: Self.date(UInt32(clamping: row.updated))),
                    root: root))
        }
        let nextCursor: ConversationPageCursor? =
            if truncated, let lastRow {
                ConversationPageCursor(modified: UInt32(clamping: lastRow.updated), key: lastRow.id)
            } else {
                nil
            }
        return SectionPage(conversations: found, hasMore: truncated && nextCursor != nil, nextCursor: nextCursor)
    }

    private static var ampUnlisted: String {
        String(localized: "Heeler lists Amp threads by running amp on a macOS or Linux Host, and couldn't run it here.")
    }

    private static func ampThreads(
        scanned section: HostConversationScan.Section, since cutoff: UInt32,
        before: ConversationPageCursor?, requestedLimit: Int
    ) throws -> SectionPage {
        guard let status = section.exitStatus else { return SectionPage(conversations: []) }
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
        let valid: [(listed: ListedConversation, ms: Int64)] = threads.compactMap { thread in
            guard let id = AmpChatConnection.threadID(thread.id), let modified = thread.modified, modified >= since
            else { return nil }
            let title = thread.title?.trimmingCharacters(in: .whitespacesAndNewlines)
            let listed = ListedConversation(
                conversation: ResumableConversation(
                    program: .amp, sessionID: id, title: title?.isEmpty == false ? title : nil,
                    directory: thread.directory, modified: modified),
                root: section.root)
            return (listed, Int64((modified.timeIntervalSince1970 * 1000).rounded()))
        }
        .sorted {
            if $0.ms != $1.ms { return $0.ms > $1.ms }
            return $0.listed.conversation.sessionID > $1.listed.conversation.sessionID
        }
        let filtered = valid.filter { item in
            guard let before else { return true }
            return isOlder(modifiedMilliseconds: item.ms, key: item.listed.conversation.sessionID, than: before)
        }
        let page = Array(filtered.prefix(limit))
        let loadedTotal = (before?.loadedCount ?? 0) + page.count
        let oldestRawWithinWindow = threads.last?.modified.map { $0 >= since } ?? false
        let mayHaveMore = filtered.count > limit || (threads.count >= requestedLimit && oldestRawWithinWindow)
        let hasMore = mayHaveMore && loadedTotal < ampMaxLimit && !page.isEmpty
        let nextCursor: ConversationPageCursor? =
            if hasMore, let last = page.last {
                ConversationPageCursor(
                    modified: UInt32(clamping: last.ms / 1000),
                    key: last.listed.conversation.sessionID,
                    loadedCount: loadedTotal,
                    modifiedMilliseconds: last.ms)
            } else {
                nil
            }
        return SectionPage(conversations: page.map(\.listed), hasMore: hasMore && nextCursor != nil, nextCursor: nextCursor)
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
    var scanProgram: HostConversationScan.Program? { HostConversationScan.Program(rawValue: rawValue) }
}
