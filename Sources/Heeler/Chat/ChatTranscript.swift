import Foundation

/// The program that writes the transcript a Chat reads. Each one gets its own
/// adapter: the files share nothing beyond being JSON Lines, and herdr, not
/// the file, says which program an Agent runs. OpenCode keeps its
/// conversations in a store Chat reads by query instead (ADR 0025). `agy` is
/// Antigravity CLI, which herdr names `antigravity_cli`.
enum ChatProgram: String, Codable, Sendable, CaseIterable {
    case claude
    case codex
    case pi
    case omp
    case grok
    case opencode
    case agy
    case amp
    case droid
    case devin

    var draftOwnerGuidance: String {
        switch self {
        case .devin: String(localized: "Return to the Devin session that owns this draft before sending it.")
        case .droid: String(localized: "Return to the Droid session that owns this draft before sending it.")
        default: String(localized: "Return to the conversation that owns this draft before sending it.")
        }
    }

    var pinsComposerToSession: Bool { self == .droid || self == .devin }

    /// Whether live, non-stale Background Work promotes an Idle or Done
    /// Agent's displayed Console and Composer status to Working (and keeps
    /// hidden idle-pace polling alive until that work ends).
    var promotesBackgroundWorkToWorking: Bool {
        switch self {
        case .agy, .claude: true
        case .codex, .pi, .omp, .grok, .opencode, .droid, .devin, .amp: false
        }
    }
}

/// What herdr last reported the Agent doing. Adapters need it only to tell a
/// tool that is still running from one that never got a result; everything
/// else they read from the file.
enum ChatAgentActivity: Sendable, Equatable {
    case idle
    case working
    case blocked
    case unknown
}

/// A stable identity for one item in a conversation. Adapters derive it from
/// the program's own ids (a record uuid, a tool call id, a turn item id), or
/// from a byte offset when the program has none, so the same item keeps its
/// id across reloads, older-history pages and the cache.
struct ChatEntryID: RawRepresentable, Hashable, Codable, Sendable, CustomStringConvertible {
    let rawValue: String

    init(rawValue: String) {
        self.rawValue = rawValue
    }

    init(_ rawValue: String) {
        self.rawValue = rawValue
    }

    var description: String { rawValue }

    init(from decoder: any Decoder) throws {
        rawValue = try decoder.singleValueContainer().decode(String.self)
    }

    func encode(to encoder: any Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(rawValue)
    }
}

/// One rendered item of a conversation: a message, a tool, a notice. Entries
/// are normalized and program-neutral so the list, the cache and the Blocked
/// cards never parse a transcript format themselves.
struct ChatEntry: Identifiable, Equatable, Codable, Sendable {
    let id: ChatEntryID
    /// Where the line that places this entry starts in its file. It orders
    /// entries within one file and tells pending-echo matching which entries
    /// arrived after a send.
    var sourceOffset: UInt64
    var content: Content

    init(id: ChatEntryID, sourceOffset: UInt64, content: Content) {
        self.id = id
        self.sourceOffset = sourceOffset
        self.content = content
    }

    enum Content: Equatable, Codable, Sendable {
        case user(ChatUserMessage)
        case assistant(ChatAssistantMessage)
        case reasoning(ChatReasoning)
        case tool(ChatToolActivity)
        case plan(ChatPlan)
        case questions(ChatQuestionSet)
        case notice(ChatNotice)
        case divider(ChatDivider)
    }
}

/// A prompt the user sent. The text is shown verbatim, never as Markdown,
/// because it is what the person typed.
struct ChatUserMessage: Equatable, Codable, Sendable {
    var text: String
    /// Images the prompt carried. Chat never loads image data from a
    /// transcript.
    var imageCount: Int
    /// The Host files the prompt's images were pasted from, in order, as
    /// the program recorded them, which its `[Image #N]` placeholders open.
    /// Fewer than `imageCount` when an image came from no file, such as the
    /// clipboard.
    var imagePaths: [String]
    /// Short labels for other attachments the program recorded (a mention, a
    /// file reference), shown as chips.
    var attachmentLabels: [String]
    /// Set when the prompt invoked a command or skill. Both programs display
    /// as `/name arguments`, whatever the program itself records.
    var command: ChatCommandInvocation?
    /// Where the prompt stands against the turn it was sent during.
    var delivery: Delivery

    /// Whether the program has the prompt yet, and whether it joined a
    /// running turn rather than opening one.
    enum Delivery: String, Codable, Sendable {
        /// Taken when sent, or as the prompt that opened a later turn.
        case direct
        /// Sent while a turn ran and held by the program, which has not
        /// delivered it yet. Only a program that records the wait shows it.
        case queued
        /// Delivered into a turn that was running, which it joins instead
        /// of opening a turn of its own.
        case steered
    }

    init(
        text: String, imageCount: Int = 0, imagePaths: [String] = [], attachmentLabels: [String] = [],
        command: ChatCommandInvocation? = nil, delivery: Delivery = .direct
    ) {
        self.text = text
        self.imageCount = imageCount
        self.imagePaths = imagePaths
        self.attachmentLabels = attachmentLabels
        self.command = command
        self.delivery = delivery
    }

    private enum CodingKeys: String, CodingKey {
        case text, imageCount, imagePaths, attachmentLabels, command, delivery
        /// Saved before `delivery`: true for a prompt taken during a turn.
        case wasQueued
    }

    /// A message saved before image paths were kept has none, so other
    /// programs' cached conversations still read. One saved before
    /// `delivery` says only whether it came during a turn; the cache never
    /// keeps a prompt still queued, so that one was delivered into it.
    init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        text = try container.decode(String.self, forKey: .text)
        imageCount = try container.decode(Int.self, forKey: .imageCount)
        imagePaths = try container.decodeIfPresent([String].self, forKey: .imagePaths) ?? []
        attachmentLabels = try container.decode([String].self, forKey: .attachmentLabels)
        command = try container.decodeIfPresent(ChatCommandInvocation.self, forKey: .command)
        if let delivery = try container.decodeIfPresent(Delivery.self, forKey: .delivery) {
            self.delivery = delivery
        } else {
            delivery = try container.decodeIfPresent(Bool.self, forKey: .wasQueued) == true ? .steered : .direct
        }
    }

    func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(text, forKey: .text)
        try container.encode(imageCount, forKey: .imageCount)
        try container.encode(imagePaths, forKey: .imagePaths)
        try container.encode(attachmentLabels, forKey: .attachmentLabels)
        try container.encodeIfPresent(command, forKey: .command)
        try container.encode(delivery, forKey: .delivery)
    }


    /// What the bubble shows: a command reads as `/name arguments`.
    var displayText: String {
        guard let command else { return text }
        return command.displayText
    }

    static var queuedLabel: String {
        String(
            localized: "Queued",
            comment: "Chat: on a message the Agent's program holds in its queue and has not received yet.")
    }

    var queuedShellCommand: String? {
        guard delivery == .queued, command == nil, text.hasPrefix("!") else { return nil }
        let command = text.dropFirst().trimmingCharacters(in: .whitespaces)
        return command.isEmpty ? nil : command
    }
}

/// A command or skill invocation, normalized to the slash form Chat uses for
/// both programs (Codex records skills as `$name`).
struct ChatCommandInvocation: Equatable, Codable, Sendable {
    /// The name without its sigil.
    var name: String
    var arguments: String

    init(name: String, arguments: String = "") {
        self.name = name
        self.arguments = arguments
    }

    var displayText: String {
        arguments.isEmpty ? "/\(name)" : "/\(name) \(arguments)"
    }
}

/// Text the model wrote, rendered as Markdown.
struct ChatAssistantMessage: Equatable, Codable, Sendable {
    var text: String

    init(text: String) {
        self.text = text
    }
}

/// A reasoning block, folded by default. Claude often records only a
/// signature, so the text may be empty while the duration is known.
struct ChatReasoning: Equatable, Codable, Sendable {
    var text: String
    var durationMilliseconds: Int?

    init(text: String, durationMilliseconds: Int? = nil) {
        self.text = text
        self.durationMilliseconds = durationMilliseconds
    }
}

/// Recorded collaboration events for one subagent. Identity is the complete
/// path; the display name is not unique across nested tasks.
struct ChatSubagentActivity: Equatable, Codable, Sendable {
    var agentPath: String?
    var events: [String]
}

/// One tool call, shown as a single row that expands to its output.
struct ChatToolActivity: Equatable, Codable, Sendable {
    enum Kind: String, Codable, Sendable {
        case command
        case fileEdit
        case fileWrite
        case fileRead
        case search
        /// A directory listing: Codex `list_files`, Pi and Oh My Pi `ls`,
        /// Claude Code `LS`.
        case listing
        case web
        case agent
        case question
        case todo
        case mcp
        case image
        case other
    }

    enum Status: String, Codable, Sendable {
        /// No result yet and the turn is still open.
        case running
        /// No result yet and herdr reports the Agent Blocked on it.
        case awaitingApproval
        case succeeded
        case failed
        /// The user (or a permission rule) declined it.
        case declined
        /// The user interrupted it.
        case interrupted
        /// It ended without completing (an expired approval, an aborted turn).
        case notCompleted
        /// No result was ever recorded and the turn has moved on.
        case noResult
        /// A teammate the call spawned; the transcript doesn't say when it
        /// ends.
        case started
        /// The user chose to talk it over instead of answering the call's
        /// questions.
        case chatInstead
    }

    /// How the user answered the call's Blocked card in Chat.
    enum CardAnswer: Sendable {
        /// An option that allows the call.
        case allowed
        /// Stop: Esc, which declines and ends the turn.
        case stopped
    }

    /// Where reading the output again for an expanded row stands.
    enum OutputRead: Equatable, Sendable {
        case loading
        /// `preview` holds what the read found, or the earlier preview when
        /// it found none.
        case read
        /// Why the output could not be read, as the row says it. Reading
        /// again may succeed.
        case failed(String)
        /// Why the output can't be shown, as the row says it. Reading again
        /// would find the same.
        case unavailable(String)
    }

    var subagentActivity: ChatSubagentActivity?
    /// The image's absolute path on the transcript Host, never its display title.
    var imagePath: String?
    var kind: Kind
    /// The program's own tool name: `Bash`, `Edit`, `exec_command`.
    var name: String
    /// The row's primary text: a command, a path, a description.
    var title: String
    /// Secondary text, such as the command under a Bash description.
    var subtitle: String?
    /// Whether `subtitle` is the program's own sentence about the call,
    /// under a title that is its command, path or pattern, as the
    /// Antigravity CLI records them. Unset in a row saved before it was kept.
    var subtitleIsProse: Bool?
    var status: Status
    /// The user's note: feedback with a decline, or a note added to an
    /// approval.
    var note: String?
    var diff: ChatDiffStats?
    /// The files the call changed, as the program recorded them.
    var fileChanges: ChatFileChanges?
    var exitCode: Int?
    /// Questions a question tool asked, with the answers once given.
    var questions: [ChatQuestion]
    /// The tool's id in the transcript (`toolu_…`, `call_…`), used to match a
    /// Blocked card's request and the program's later records.
    var callID: String?
    /// The start of the output: what `ChatToolPreview.rowLimits` keeps, or
    /// more once an expanded row read it again. Held in memory only: the
    /// cache stores entries without tool output.
    var preview: ChatToolPreview?
    /// Where the full output can be re-read on demand.
    var output: ChatOutputReference?
    /// What the transcript can't tell: an approval given in Chat reads there
    /// like an automatic one, and Stop like a decline. Held in memory only.
    var cardAnswer: CardAnswer?
    /// Reading the output again for an expanded row. Held in memory only.
    var outputRead: OutputRead?
    /// A running call shown while nothing live backs the timeline: it ran
    /// when last seen, and may have ended since. Held in memory only.
    var isNotUpdating = false

    init(
        kind: Kind, name: String, title: String, subtitle: String? = nil,
        status: Status, note: String? = nil, diff: ChatDiffStats? = nil,
        fileChanges: ChatFileChanges? = nil, exitCode: Int? = nil, questions: [ChatQuestion] = [],
        callID: String? = nil, preview: ChatToolPreview? = nil, output: ChatOutputReference? = nil,
        subagentActivity: ChatSubagentActivity? = nil, imagePath: String? = nil
    ) {
        self.subagentActivity = subagentActivity
        self.imagePath = imagePath
        self.kind = kind
        self.name = name
        self.title = title
        self.subtitle = subtitle
        self.status = status
        self.note = note
        self.diff = diff
        self.fileChanges = fileChanges
        self.exitCode = exitCode
        self.questions = questions
        self.callID = callID
        self.preview = preview
        self.output = output
    }

    /// Whether the row's output is its file's diff: an edit or a write whose
    /// patch was recorded.
    var showsDiffAsOutput: Bool {
        (kind == .fileEdit || kind == .fileWrite) && fileChanges != nil
    }

    /// Whether an expanded row has more output text to read: none was kept,
    /// or only its start. A row whose output is a diff reads for the diff,
    /// and a call that never ran has no output to read.
    var previewIsIncomplete: Bool {
        guard ran, !showsDiffAsOutput else { return false }
        return preview?.isTruncated ?? true
    }

    /// Whether the call ran: one declined, stopped or interrupted, or a
    /// question answered with Chat Instead, has no output.
    var ran: Bool {
        guard cardAnswer != .stopped else { return false }
        switch status {
        case .declined, .interrupted, .chatInstead: return false
        default: return true
        }
    }

    /// Whether expanding the row reveals a detail block beneath its header.
    var hasExpandableDetails: Bool {
        if let subtitle, !subtitle.isEmpty { return true }
        if let note, !note.isEmpty { return true }
        if !questions.isEmpty { return true }
        if showsDiffAsOutput, fileChanges != nil { return true }
        if preview != nil { return true }
        if let outputRead {
            switch outputRead {
            case .loading, .failed, .unavailable: return true
            case .read: return ran
            }
        }
        return ran
    }

    // `preview`, `cardAnswer`, `outputRead` and `isNotUpdating` are
    // deliberately absent: decoding leaves them unset.
    private enum CodingKeys: String, CodingKey {
        case kind, name, title, subtitle, subtitleIsProse, status, note, diff, fileChanges, exitCode, questions, callID, output
        case subagentActivity, imagePath
    }
}

/// Added and removed line counts for a file change.
struct ChatDiffStats: Equatable, Codable, Sendable {
    var added: Int
    var removed: Int
    var files: Int

    init(added: Int, removed: Int, files: Int = 1) {
        self.added = added
        self.removed = removed
        self.files = files
    }
}

/// The files a tool call changed, as the program recorded them: Claude
/// Code's diff of what a Bash command changed in its repository, or an
/// edit's patch. Chat lists them under the call, as Claude Code's terminal
/// does.
struct ChatFileChanges: Equatable, Codable, Sendable {
    var files: [ChatFileChange]
    /// Changed files recorded without a diff: binary or mode-only changes,
    /// diffs too large to record, and files past the program's limit.
    var moreFiles = 0
    /// The directory the call ran in. Paths inside it read relative to it.
    var directory: String?
    /// Another command ran in the same repository at the same time, so a
    /// change made by either may show under either.
    var isShared = false
    /// Part of the diff, or all of it, could not be taken.
    var isUnavailable = false
    /// The command was a single git command that moves the working tree,
    /// which Claude Code takes no diff of.
    var isSkipped = false
    /// The command runs a git step that can move the working tree, so the
    /// changes may be that step's rather than edits.
    var movesWorkingTree = false

    /// What every decoded row keeps of each file's hunks: as much as a file
    /// shows when it opens in its row.
    static let rowLimits = ChatToolPreview.Limits(lines: 40, bytes: 32 * 1_024)
    /// What each file keeps when an expanded row reads its record again.
    static let expandedLimits = ChatToolPreview.Limits(lines: 2_000, bytes: 512 * 1_024)
    /// The most files a row lists; the rest count in `moreFiles`.
    static let maximumFiles = 20

    /// The limits `ChatFileChange.init(path:kind:recorded:)` applies:
    /// `rowLimits`, except while an expanded row's record is decoded again.
    @TaskLocal static var limits = rowLimits

    /// How a file's path reads under its call: relative to the directory
    /// the call ran in when inside it, otherwise as recorded.
    func displayPath(of file: ChatFileChange) -> String {
        Self.displayPath(file.path, in: directory)
    }

    /// `path` relative to `directory` when inside it. macOS firmlinks
    /// `/tmp`, `/var` and `/etc` to the same roots under `/private`, so a
    /// program may record either form on each side. No other `/private`
    /// path has a second spelling, here or on any other Host.
    static func displayPath(_ path: String, in directory: String?) -> String {
        guard let directory, !directory.isEmpty else { return path }
        func relative(_ path: String, to directory: String) -> String? {
            let prefix = directory.hasSuffix("/") ? directory : directory + "/"
            guard path.hasPrefix(prefix), path.count > prefix.count else { return nil }
            return String(path.dropFirst(prefix.count))
        }
        func unaliased(_ path: String) -> String {
            for root in ["/private/tmp", "/private/var", "/private/etc"]
            where path == root || path.hasPrefix(root + "/") {
                return String(path.dropFirst("/private".count))
            }
            return path
        }
        return relative(path, to: directory) ?? relative(unaliased(path), to: unaliased(directory)) ?? path
    }

    /// The changes as Copy and Select Text take them: each file's line, then
    /// the hunks the row holds.
    var copyText: String {
        files.map { file in
            var lines = ["\(file.kind.label) \(displayPath(of: file)) (+\(file.added) -\(file.removed))"]
            for hunk in file.hunks {
                lines.append("@@ -\(hunk.oldStart),\(hunk.oldLines) +\(hunk.newStart),\(hunk.newLines) @@")
                lines.append(contentsOf: hunk.lines)
            }
            return lines.joined(separator: "\n")
        }.joined(separator: "\n\n")
    }
}

/// One file a tool call changed.
struct ChatFileChange: Equatable, Codable, Sendable {
    enum Kind: String, Codable, Sendable {
        case updated
        case created
        case deleted
        /// Written whole, over a file that may or may not have existed: Oh
        /// My Pi's write records its content and no diff.
        case written

        /// The word Claude Code's terminal puts before the path.
        var label: String {
            switch self {
            case .updated: "Updated"
            case .created: "Created"
            case .deleted: "Deleted"
            case .written: "Wrote"
            }
        }
    }

    /// The path as recorded: absolute for Claude Code.
    var path: String
    var kind: Kind
    var added: Int
    var removed: Int
    /// The diff lines of the recorded hunks, kept or not.
    var lineCount: Int
    /// The recorded hunks, up to `ChatFileChanges.limits` of their lines.
    /// Held in memory only: the cache stores entries without tool output.
    var hunks: [ChatDiffHunk] = []
    /// The last kept line was cut short. Held in memory only.
    var isLineCut = false

    /// Whether `hunks` holds every recorded line in full.
    var isComplete: Bool {
        !isLineCut && hunks.reduce(0) { $0 + $1.diffLineCount } >= lineCount
    }

    init(path: String, kind: Kind, added: Int, removed: Int, lineCount: Int, hunks: [ChatDiffHunk] = []) {
        self.path = path
        self.kind = kind
        self.added = added
        self.removed = removed
        self.lineCount = lineCount
        self.hunks = hunks
    }

    /// A change from its recorded hunks: every line counts, and `hunks`
    /// keeps them up to `ChatFileChanges.limits`.
    init(path: String, kind: Kind, recorded: [ChatDiffHunk]) {
        var added = 0
        var removed = 0
        var lineCount = 0
        for line in recorded.lazy.flatMap(\.lines) where !ChatDiffHunk.isNewlineMarker(line) {
            lineCount += 1
            if line.hasPrefix("+") { added += 1 }
            if line.hasPrefix("-") { removed += 1 }
        }
        self.init(path: path, kind: kind, added: added, removed: removed, lineCount: lineCount)
        let kept = Self.keeping(recorded, within: ChatFileChanges.limits)
        hunks = kept.hunks
        isLineCut = kept.isLineCut
    }

    /// A file's whole text as one hunk of added lines, for a write that
    /// recorded its content and no diff. Only the lines a row can keep are
    /// split out; the counts cover the whole text.
    static func allAdded(path: String, content: String, kind: Kind) -> ChatFileChange {
        let count = lineCount(content)
        let lines = content.utf8
            .split(separator: 0x0A, maxSplits: ChatFileChanges.limits.lines, omittingEmptySubsequences: false)
            .prefix(min(count, ChatFileChanges.limits.lines))
            .map { "+" + String(decoding: $0, as: UTF8.self) }
        let hunks = lines.isEmpty ? [] : [ChatDiffHunk(oldStart: 0, oldLines: 0, newStart: 1, newLines: count, lines: lines)]
        var change = ChatFileChange(path: path, kind: kind, recorded: hunks)
        change.added = count
        change.lineCount = count
        return change
    }

    /// Lines in a file's text: a final newline ends the last line rather
    /// than starting another.
    private static func lineCount(_ text: String) -> Int {
        guard !text.isEmpty else { return 0 }
        let newlines = text.utf8.reduce(0) { $1 == 0x0A ? $0 + 1 : $0 }
        return text.utf8.last == 0x0A ? newlines : newlines + 1
    }

    /// The change with no more of its hunks than `limits` allow, as a row
    /// shows it.
    func keeping(_ limits: ChatToolPreview.Limits) -> ChatFileChange {
        let kept = Self.keeping(hunks, within: limits)
        guard !kept.isAll else { return self }
        var change = self
        change.hunks = kept.hunks
        change.isLineCut = kept.isLineCut
        return change
    }

    /// The start of `hunks` within `limits`, never splitting a character:
    /// whether that is all of them, and whether its last line was cut
    /// short. A first line longer than the limit keeps its start.
    private static func keeping(
        _ hunks: [ChatDiffHunk], within limits: ChatToolPreview.Limits
    ) -> (hunks: [ChatDiffHunk], isAll: Bool, isLineCut: Bool) {
        var result: [ChatDiffHunk] = []
        var isLineCut = false
        var keptLines = 0
        var keptBytes = 0
        for hunk in hunks {
            var kept = hunk
            kept.lines = []
            var isFull = false
            for line in hunk.lines {
                let isMarker = ChatDiffHunk.isNewlineMarker(line)
                if !isMarker, keptLines == limits.lines {
                    isFull = true
                    break
                }
                let size = line.utf8.count
                if keptBytes + size > limits.bytes {
                    if keptLines == 0, !isMarker {
                        kept.lines.append(Self.prefix(of: line, bytes: limits.bytes))
                        keptLines += 1
                        isLineCut = true
                    }
                    isFull = true
                    break
                }
                kept.lines.append(line)
                keptBytes += size
                if !isMarker { keptLines += 1 }
            }
            if !kept.lines.isEmpty { result.append(kept) }
            if isFull { return (result, false, isLineCut) }
        }
        return (result, true, false)
    }

    private static func prefix(of line: String, bytes: Int) -> String {
        var end = line.startIndex
        var size = 0
        for index in line.indices {
            let next = size + line[index].utf8.count
            guard next <= bytes else { break }
            size = next
            end = line.index(after: index)
        }
        return String(line[..<end])
    }

    // `hunks` and `isLineCut` are deliberately absent: decoding leaves the
    // change without its lines, which an expanded row reads again.
    private enum CodingKeys: String, CodingKey {
        case path, kind, added, removed, lineCount
    }
}

/// A hunk as the program recorded it.
struct ChatDiffHunk: Equatable, Sendable {
    var oldStart: Int
    var oldLines: Int
    var newStart: Int
    var newLines: Int
    /// Each line starts with ` `, `-` or `+`; a line starting with `\` says
    /// the line before it has no final newline.
    var lines: [String]

    /// The lines that are lines of the file, without newline markers.
    var diffLineCount: Int {
        lines.reduce(0) { Self.isNewlineMarker($1) ? $0 : $0 + 1 }
    }

    /// `\ No newline at end of file`, which belongs to the line before.
    static func isNewlineMarker(_ line: String) -> Bool {
        line.hasPrefix("\\")
    }
}

/// The capped start of a tool's output.
struct ChatToolPreview: Equatable, Sendable {
    /// At most the lines and UTF-8 bytes `limits` allowed when it was
    /// capped.
    var text: String
    /// True when the output continued past the cap.
    var isTruncated: Bool
    /// Images in the output, shown as placeholders.
    var imageCount: Int

    /// How much of an output a preview keeps.
    struct Limits: Equatable, Sendable {
        var lines: Int
        var bytes: Int
    }

    /// What every decoded row keeps.
    static let rowLimits = Limits(lines: 40, bytes: 8 * 1_024)
    /// What an expanded row keeps when it reads the output again.
    static let expandedLimits = Limits(lines: 1_000, bytes: 64 * 1_024)
    /// The longest line an expanded row reads again.
    static let maximumFetchBytes = 1_024 * 1_024

    /// The limits `init(capping:)` applies: `rowLimits`, except while an
    /// expanded row's output is decoded again.
    @TaskLocal static var limits = rowLimits

    init(text: String, isTruncated: Bool, imageCount: Int = 0) {
        self.text = text
        self.isTruncated = isTruncated
        self.imageCount = imageCount
    }

    /// Caps `output` at `limits`, never splitting a character.
    init(capping output: String, imageCount: Int = 0, limits: Limits = ChatToolPreview.limits) {
        var lines = 0
        var bytes = 0
        var end = output.startIndex
        var truncated = false
        for index in output.indices {
            let character = output[index]
            let size = character.utf8.count
            if bytes + size > limits.bytes {
                truncated = true
                break
            }
            if character == "\n" || character == "\r\n" {
                lines += 1
                if lines == limits.lines {
                    truncated = output.index(after: index) < output.endIndex
                    break
                }
            }
            bytes += size
            end = output.index(after: index)
        }
        self.init(text: String(output[..<end]), isTruncated: truncated, imageCount: imageCount)
    }
}

/// Where a tool's full output lives: one line of a transcript file.
struct ChatOutputReference: Equatable, Codable, Sendable {
    /// The file, or nil for the conversation's own transcript.
    var path: String?
    var offset: UInt64
    var length: Int
    /// The result to fetch when a single record holds multiple tool calls.
    var callID: String?

    init(path: String? = nil, offset: UInt64, length: Int, callID: String? = nil) {
        self.path = path
        self.offset = offset
        self.length = length
        self.callID = callID
    }
}

/// A tool's output decoded again from the line its row references. Either
/// form carries the files the call changed, kept up to
/// `ChatFileChanges.limits`, when the line records any.
enum ChatToolOutput: Equatable, Sendable {
    /// The output as `ChatToolPreview.limits` caps it; nil when the call
    /// recorded none.
    case preview(ChatToolPreview?, fileChanges: ChatFileChanges? = nil)
    /// The program moved the output to this file. `fallback` is what the
    /// line itself keeps.
    case file(String, fallback: ChatToolPreview?, fileChanges: ChatFileChanges? = nil)
}

/// What reading a tool's line again for an expanded row found.
struct ChatExpandedOutput: Equatable, Sendable {
    /// The output up to `ChatToolPreview.expandedLimits`; nil when it has
    /// nothing to show.
    var preview: ChatToolPreview?
    /// The files the call changed, each up to
    /// `ChatFileChanges.expandedLimits`; nil when the line records none.
    var fileChanges: ChatFileChanges?

    init(preview: ChatToolPreview? = nil, fileChanges: ChatFileChanges? = nil) {
        self.preview = preview
        self.fileChanges = fileChanges
    }
}

/// A plan the Agent proposed, rendered as Markdown.
struct ChatPlan: Equatable, Codable, Sendable {
    var text: String
    /// The plan file the program wrote, when it names one.
    var filePath: String?
    var status: ChatToolActivity.Status
    /// Feedback with a rejection, or a note added to an approval.
    var note: String?
    var callID: String?
    /// What the transcript can't tell: an approval given in Chat, or the
    /// card's Stop, which reads there like a decline. Held in memory only.
    var cardAnswer: ChatToolActivity.CardAnswer?

    // `cardAnswer` is deliberately absent: decoding leaves it nil.
    private enum CodingKeys: String, CodingKey {
        case text, filePath, status, note, callID
    }

    init(
        text: String, filePath: String? = nil, status: ChatToolActivity.Status,
        note: String? = nil, callID: String? = nil
    ) {
        self.text = text
        self.filePath = filePath
        self.status = status
        self.note = note
        self.callID = callID
    }
}

/// One question the Agent asked, with the answer once there is one.
struct ChatQuestion: Equatable, Codable, Sendable {
    /// An option as the call lists it. A string literal is an option
    /// without a description.
    struct Option: Equatable, Codable, Sendable, ExpressibleByStringLiteral {
        var label: String
        /// The call's `description`, shown under the label.
        var detail: String?
        /// Claude's `preview`: what choosing the option gives, as text the
        /// terminal draws in a box beside the options.
        var preview: String?

        init(label: String, detail: String? = nil, preview: String? = nil) {
            self.label = label
            self.detail = detail
            self.preview = preview
        }

        init(stringLiteral label: String) {
            self.init(label: label)
        }
    }

    /// The program's id for the question, when it has one.
    var id: String?
    var header: String?
    var text: String
    var options: [Option]
    /// Claude's `multiSelect`: the answer may be several options.
    var isMultiSelect: Bool
    /// The option the Agent recommends, by index, when it names one (Oh
    /// My Pi's `recommended`).
    var recommendedIndex: Int?
    var answer: String?
    /// The user skipped the question, so it has no answer by choice:
    /// Antigravity CLI records each skip (`User Skipped`), where other
    /// programs leave an unanswered question without one.
    var isSkipped = false
    /// An answer given in Chat that the program holds back: Codex records
    /// an asynchronous answer only once it sends it, after its next tool
    /// call. Held in memory only.
    var queuedAnswer: String?

    init(
        id: String? = nil, header: String? = nil, text: String, options: [Option] = [],
        isMultiSelect: Bool = false, recommendedIndex: Int? = nil, answer: String? = nil, isSkipped: Bool = false
    ) {
        self.id = id
        self.header = header
        self.text = text
        self.options = options
        self.isMultiSelect = isMultiSelect
        self.recommendedIndex = recommendedIndex
        self.answer = answer
        self.isSkipped = isSkipped
    }

    /// Claude draws a single-select question whose options have previews
    /// with the focused option's preview beside them, and answers it on
    /// Enter alone.
    var hasPreviews: Bool {
        !isMultiSelect && options.contains { $0.preview != nil }
    }

    // `queuedAnswer` is deliberately absent: decoding leaves it nil. An
    // entry cached before `recommendedIndex` decodes without one.
    private enum CodingKeys: String, CodingKey {
        case id, header, text, options, isMultiSelect, recommendedIndex, answer, isSkipped
    }

    init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decodeIfPresent(String.self, forKey: .id)
        header = try container.decodeIfPresent(String.self, forKey: .header)
        text = try container.decode(String.self, forKey: .text)
        options = try container.decode([Option].self, forKey: .options)
        isMultiSelect = try container.decode(Bool.self, forKey: .isMultiSelect)
        recommendedIndex = try container.decodeIfPresent(Int.self, forKey: .recommendedIndex)
        answer = try container.decodeIfPresent(String.self, forKey: .answer)
        // An entry cached before `isSkipped` decodes as not skipped, rather
        // than failing and dropping every program's cached document.
        isSkipped = try container.decodeIfPresent(Bool.self, forKey: .isSkipped) ?? false
    }
}

/// Questions the Agent asked outside a tool call (Codex's asynchronous
/// questions). Unanswered ones feed the question card.
struct ChatQuestionSet: Equatable, Codable, Sendable {
    var questions: [ChatQuestion]

    init(questions: [ChatQuestion]) {
        self.questions = questions
    }
}

/// A system row: something that happened in the conversation that is
/// neither a message nor a tool.
struct ChatNotice: Equatable, Codable, Sendable {
    enum Kind: String, Codable, Sendable {
        /// A command the program ran itself (`/compact`, `/model`).
        case command
        /// A shell command the user ran in the program's shell mode.
        case shellCommand
        /// Python the user ran in the program's Python mode (Oh My Pi's `$`).
        case pythonCommand
        /// A background task finished.
        case taskNotification
        /// The user interrupted the turn.
        case interrupted
        /// The turn stopped (Codex aborts, budget limits).
        case stopped
        /// The model provider returned an error.
        case error
        /// The program switched models.
        case modelChange
        /// The Agent entered plan mode.
        case planMode
        /// A hook's prompt or output.
        case hook
        /// Code review mode started or ended.
        case review
        /// Answers to questions asked outside a tool.
        case answered
        /// A scheduled task fired and started a turn of its own.
        case scheduledTask
        case information
        case warning
        /// Anything else worth a line.
        case system
    }

    var kind: Kind
    var title: String
    var detail: String?
    /// The text as recorded when `detail` shows a readable form of it (an
    /// API error's message out of its JSON); Copy gives this.
    var rawDetail: String?
    var questions: [ChatQuestion]

    /// Input shown with the same bubble as an ordinary user message.
    var userCommandText: String? {
        switch kind {
        case .command: title.hasPrefix("/") ? title : nil
        case .shellCommand: "! " + title
        case .pythonCommand: "$ " + title
        default: nil
        }
    }

    init(
        kind: Kind, title: String, detail: String? = nil, rawDetail: String? = nil, questions: [ChatQuestion] = []
    ) {
        self.kind = kind
        self.title = title
        self.detail = detail
        self.rawDetail = rawDetail
        self.questions = questions
    }
}

/// A full-width separator.
struct ChatDivider: Equatable, Codable, Sendable {
    enum Kind: String, Codable, Sendable {
        /// The program compacted its context. History above stays visible.
        case compaction
        /// History before this point could not be read.
        case historyUnavailable
    }

    var kind: Kind
    var detail: String?

    init(kind: Kind, detail: String? = nil) {
        self.kind = kind
        self.detail = detail
    }

    /// How many of the preview's lines the divider shows and reads aloud.
    static let previewLines = 3

    /// A compaction divider previewing `summary`. Every program writes its
    /// summary in Markdown, which the divider does not draw: it previews as
    /// plain lines (`ChatMarkdown.plainText`), capped like a row's output.
    static func compaction(summary: String?) -> ChatDivider {
        let preview = summary.map { ChatToolPreview(capping: ChatMarkdown.plainText($0)).text }
        return ChatDivider(kind: .compaction, detail: preview?.isEmpty == false ? preview : nil)
    }

    /// What VoiceOver reads after the title: the lines the divider shows,
    /// not the whole multi-section summary.
    var accessibilityPreview: String? {
        guard kind == .compaction, let detail, !detail.isEmpty else { return nil }
        return detail.split(separator: "\n", omittingEmptySubsequences: true)
            .prefix(Self.previewLines).joined(separator: "\n")
    }
}

/// A request the transcript shows as unresolved: a tool call without a
/// result, or a question without an answer. A Blocked card matches the
/// dialog on screen against these to show the full content; the screen
/// always decides the options.
struct ChatPendingRequest: Equatable, Sendable {
    struct ConfirmedPlanFile: Codable, Equatable, Sendable {
        var path: String
        var sha256: String
    }
    var entryID: ChatEntryID
    var callID: String?
    var kind: ChatToolActivity.Kind
    /// The program's tool name.
    var toolName: String
    /// What a screen parse matches on: the command, path, URL or question.
    var summary: String
    var detail: String?
    var questions: [ChatQuestion]
    var planFilePath: String?
    var confirmedPlanFile: ConfirmedPlanFile?
    /// The change a file call would make, for a card whose dialog the
    /// screen cuts short: Antigravity CLI's edit and write calls.
    var fileChanges: ChatFileChanges?

    init(
        entryID: ChatEntryID, callID: String?, kind: ChatToolActivity.Kind, toolName: String,
        summary: String, detail: String? = nil, questions: [ChatQuestion] = [],
        planFilePath: String? = nil, fileChanges: ChatFileChanges? = nil
    ) {
        self.entryID = entryID
        self.callID = callID
        self.kind = kind
        self.toolName = toolName
        self.summary = summary
        self.detail = detail
        self.questions = questions
        self.planFilePath = planFilePath
        self.fileChanges = fileChanges
    }
}

/// A prompt as the program recorded it, offered to pending-echo matching.
/// Some records never become a bubble (Claude's queue operations), so this
/// is separate from the entries.
struct ChatRecordedPrompt: Equatable, Sendable {
    var offset: UInt64
    var text: String
    /// The bubble the prompt produced, when one shows.
    var entryID: ChatEntryID?
    /// For a prompt recorded as only one `[Image #N]`, the paths its image
    /// was pasted as, as the program read them; empty when the record does
    /// not say (Claude Code's enqueue). Nil for any other prompt. A send of
    /// one path matches such a prompt when it names one of them.
    var pastedImagePaths: [String]?
    /// Whether `text` still holds `[Image #N]` placeholders because the
    /// record has not named their files yet (a Claude Code `enqueue`, or a
    /// `queued_command` absorbed mid-turn without source notes).
    var hasUnresolvedImagePlaceholders: Bool

    init(
        offset: UInt64, text: String, entryID: ChatEntryID? = nil, pastedImagePaths: [String]? = nil,
        hasUnresolvedImagePlaceholders: Bool = false
    ) {
        self.offset = offset
        self.text = text
        self.entryID = entryID
        self.pastedImagePaths = pastedImagePaths
        self.hasUnresolvedImagePlaceholders = hasUnresolvedImagePlaceholders
    }

    /// Whether `text` is one `[Image #N]` placeholder and nothing else.
    static func isImagePlaceholder(_ text: String) -> Bool {
        guard let pattern = try? Regex(#"\[Image #[0-9]+\]"#) else { return false }
        return text.trimmingCharacters(in: .whitespacesAndNewlines).wholeMatch(of: pattern) != nil
    }

    /// Whether `text` contains at least one `[Image #N]` placeholder.
    static func containsImagePlaceholder(_ text: String) -> Bool {
        guard let pattern = try? Regex(#"\[Image #[0-9]+\]"#) else { return false }
        return text.contains(pattern)
    }

    /// The path a sent text names when it is exactly one path, the way
    /// Codex's TUI reads a paste as an image path (`normalize_pasted_path`):
    /// a `file://` URL, optionally in one pair of quotes, else a single
    /// shell word. Paths compare as written; Heeler sends absolute ones.
    static func pastedPath(in text: String) -> String? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        var unquoted = Substring(trimmed)
        if trimmed.count >= 2,
            let first = trimmed.first, first == "\"" || first == "'", trimmed.last == first
        {
            unquoted = trimmed.dropFirst().dropLast()
        }
        if unquoted.hasPrefix("file://") {
            return URL(string: String(unquoted)).flatMap { $0.isFileURL ? $0.path(percentEncoded: false) : nil }
        }
        guard let words = shellWords(trimmed), words.count == 1 else { return nil }
        return words[0]
    }

    /// POSIX shell words: quotes group, a backslash escapes outside single
    /// quotes. Nil for an unterminated quote.
    private static func shellWords(_ text: String) -> [String]? {
        var words: [String] = []
        var word = ""
        var inWord = false
        var characters = text.makeIterator()
        while let character = characters.next() {
            switch character {
            case "'":
                inWord = true
                var closed = false
                while let next = characters.next() {
                    if next == "'" {
                        closed = true
                        break
                    }
                    word.append(next)
                }
                guard closed else { return nil }
            case "\"":
                inWord = true
                var closed = false
                while let next = characters.next() {
                    if next == "\"" {
                        closed = true
                        break
                    }
                    if next == "\\", let escaped = characters.next() {
                        if !"$`\"\\\n".contains(escaped) {
                            word.append("\\")
                        }
                        word.append(escaped)
                    } else {
                        word.append(next)
                    }
                }
                guard closed else { return nil }
            case "\\":
                inWord = true
                if let escaped = characters.next() {
                    word.append(escaped)
                }
            case _ where character.isWhitespace:
                if inWord {
                    words.append(word)
                    word = ""
                    inWord = false
                }
            default:
                inWord = true
                word.append(character)
            }
        }
        if inWord {
            words.append(word)
        }
        return words
    }

    /// `text` with its `[Image #N]` placeholders replaced, in order, by the
    /// paths the images were pasted as, so it compares with the text Heeler
    /// sent. A paste that is only an image path is recorded as `[Image #1]`
    /// plus the image by Claude Code and Codex alike. Unchanged unless each
    /// placeholder has exactly one path.
    static func replacingImagePlaceholders(in text: String, with paths: [String]) -> String {
        guard let pattern = try? Regex(#"\[Image #[0-9]+\]"#) else { return text }
        let placeholders = text.ranges(of: pattern)
        guard !placeholders.isEmpty, placeholders.count == paths.count else { return text }
        var result = ""
        var cursor = text.startIndex
        for (range, path) in zip(placeholders, paths) {
            result += text[cursor..<range.lowerBound]
            result += path
            cursor = range.upperBound
        }
        result += text[cursor...]
        return result
    }
}

struct ChatStep: Equatable, Codable, Sendable {
    enum Status: String, Equatable, Codable, Sendable {
        case pending
        case inProgress = "in_progress"
        case done
        case skipped
        case failed

        var isFinished: Bool {
            switch self {
            case .done, .skipped, .failed: true
            case .pending, .inProgress: false
            }
        }
    }

    var title: String
    var status: Status
}

struct ChatStepList: Equatable, Codable, Sendable {
    var steps: [ChatStep]
    var updatedAtOffset: UInt64

    var completedCount: Int { steps.count { $0.status == .done } }
    var failedCount: Int { steps.count { $0.status == .failed } }
    var skippedCount: Int { steps.count { $0.status == .skipped } }
    var inProgressSteps: [ChatStep] { steps.filter { $0.status == .inProgress } }
    var hasUnfinished: Bool { steps.contains { !$0.status.isFinished } }
    var allFinished: Bool { !steps.isEmpty && steps.allSatisfy { $0.status.isFinished } }

    var activeStep: ChatStep? {
        steps.first { $0.status == .inProgress } ?? steps.first { $0.status == .pending }
    }

    func showsInStrip(
        latestPromptOffset: UInt64?, showsFinished: Bool, hasRunningBackgroundWork: Bool
    ) -> Bool {
        guard !steps.isEmpty else { return false }
        if hasUnfinished {
            let fromCurrentTurn = updatedAtOffset >= (latestPromptOffset ?? 0)
            return fromCurrentTurn || showsFinished || hasRunningBackgroundWork
        }
        return showsFinished
    }
}

/// One piece of Background Work: a Subagent, teammate, Workflow, background
/// command, or scheduled timer/cron the program started beside the
/// conversation, as the transcript records its launch and its end. Saved with
/// the conversation only to carry a launch above a later read's window into
/// it, where that read's records can still end it.
struct ChatBackgroundWorkItem: Identifiable, Equatable, Codable, Sendable {
    enum Kind: Equatable, Codable, Sendable {
        case subagent
        /// A Claude Code agent spawned with a name: it waits on its mailbox
        /// between turns of its own, so it can run again after it ends.
        case teammate
        case workflow
        case command
        case timer
    }

    enum State: Equatable, Codable, Sendable {
        case running
        case completed
        case failed
        case stopped
    }

    /// The counts the program reports when the work ends.
    struct Usage: Equatable, Codable, Sendable {
        var tokens: Int?
        var toolUses: Int?
        var durationMilliseconds: Int?
        /// A Workflow's agents: how many it ran, finished and failed.
        var agents: Int?
        var agentsDone: Int?
        var agentsFailed: Int?

        init(
            tokens: Int? = nil, toolUses: Int? = nil, durationMilliseconds: Int? = nil, agents: Int? = nil,
            agentsDone: Int? = nil, agentsFailed: Int? = nil
        ) {
            self.tokens = tokens
            self.toolUses = toolUses
            self.durationMilliseconds = durationMilliseconds
            self.agents = agents
            self.agentsDone = agentsDone
            self.agentsFailed = agentsFailed
        }
    }

    /// The launching call's id, which its row's entry id holds.
    let id: String
    var kind: Kind
    var title: String
    /// A Subagent's type, a teammate's name, or what a Workflow says it
    /// does.
    var subtitle: String?
    var state: State
    /// Where a Workflow records its agents, on the Host; nil when it is
    /// not where Chat may read.
    var journalPath: String?
    /// Where a Claude Code background command writes its output, on the
    /// Host, whose modification time is a sign it still runs; nil when the
    /// transcript does not say.
    var outputPath: String?
    /// The task-specific output delivered by its finishing record.
    var reportedOutput: String?
    /// A numeric process exit status recorded with the background command's result.
    var exitCode: Int?
    /// The enclosing Factory Script that reported this inner command on the transcript.
    var droidScriptCallID: String?
    /// Claude Code's id for a background command's task, which a stop or a
    /// Monitor's closing event names in place of the launching call; for a
    /// teammate, its agent id, which names its files under `subagents/`.
    var taskID: String?
    var launchOffset: UInt64
    /// Where the record that says it ended starts.
    var endOffset: UInt64?
    /// On the Host's clock, from the records' timestamps. A teammate's is
    /// when its latest run started: its spawn, or the message that woke it.
    var launchedAt: Date?
    /// A later sign in the transcript that running work is still active.
    var lastActivityAt: Date?
    var endedAt: Date?
    var usage: Usage?
    /// The latest message the lead sent a teammate while the records read
    /// so far showed it running, which starts its next turn once this one
    /// ends.
    var messagedWhileRunningAt: Date?

    init(
        id: String, kind: Kind, title: String, subtitle: String? = nil, state: State = .running,
        journalPath: String? = nil, outputPath: String? = nil, launchOffset: UInt64, endOffset: UInt64? = nil,
        launchedAt: Date? = nil, lastActivityAt: Date? = nil, endedAt: Date? = nil, usage: Usage? = nil
    ) {
        self.id = id
        self.kind = kind
        self.title = title
        self.subtitle = subtitle
        self.state = state
        self.journalPath = journalPath
        self.outputPath = outputPath
        self.launchOffset = launchOffset
        self.endOffset = endOffset
        self.launchedAt = launchedAt
        self.lastActivityAt = lastActivityAt
        self.endedAt = endedAt
        self.usage = usage
    }
}

/// One turn of the conversation, as the program records it: the entries
/// from its first up to the next turn's first, in display order, and when
/// it started and ended on the Host's clock.
struct ChatTurn: Equatable, Codable, Sendable {
    enum Ending: String, Equatable, Codable, Sendable {
        case completed
        case interrupted
        case failed
    }

    /// The first entry the turn placed: the prompt, command or notice that
    /// opened it, or the first thing it wrote after an opener that shows
    /// nothing.
    var firstEntryID: ChatEntryID
    var startedAt: Date?
    var endedAt: Date?
    /// How the loaded records say it ended; nil while none does.
    var ending: Ending?

    init(firstEntryID: ChatEntryID, startedAt: Date? = nil, endedAt: Date? = nil, ending: Ending? = nil) {
        self.firstEntryID = firstEntryID
        self.startedAt = startedAt
        self.endedAt = endedAt
        self.ending = ending
    }
}

/// How a turn ended, as the records that close it say.
struct ChatTurnEnd: Equatable, Codable, Sendable {
    var ending: ChatTurn.Ending
    var endedAt: Date?
    /// How long the turn ran, when the record that closes it says: Grok
    /// Build's `elapsed_ms`.
    var duration: TimeInterval?
}

/// How a piece of Background Work ended, as one record says.
struct ChatBackgroundWorkEnd: Equatable, Sendable {
    var state: ChatBackgroundWorkItem.State
    /// Where the record starts.
    var offset: UInt64
    var endedAt: Date?
    var usage: ChatBackgroundWorkItem.Usage?

    init(
        state: ChatBackgroundWorkItem.State, offset: UInt64, endedAt: Date? = nil,
        usage: ChatBackgroundWorkItem.Usage? = nil
    ) {
        self.state = state
        self.offset = offset
        self.endedAt = endedAt
        self.usage = usage
    }
}

/// How many running Background Work items of `kind` launched above
/// `windowStart` can still be running at `end.offset`, once in-window active
/// items are counted against a turn-end record's pending count.
struct ChatTurnPendingAllowance: Equatable, Sendable {
    var kind: ChatBackgroundWorkItem.Kind
    var carriedSlots: Int
    var end: ChatBackgroundWorkEnd
}

/// A command Antigravity CLI sent to a background task, as the transcript
/// shows it. agy delivers a task's end only with the next prompt once its
/// turn was stopped, so a command can read running after it ended.
struct ChatBackgroundCommand: Equatable, Sendable {
    /// The call's entry id.
    let callID: String
    /// `CommandLine`, which agy's `/tasks` panel names the task by.
    let command: String?
    /// Neither the task's end nor a restart has come.
    let isRunning: Bool
    /// `IsDaemon`: a server or watcher meant to outlive the turn, which agy's
    /// own headless runs leave running too.
    let isDaemon: Bool

    /// What Chat's Stop ends.
    var isStoppable: Bool { isRunning && !isDaemon }
}

/// What one record says about a Claude Code teammate (ADR 0024). A teammate
/// waits on its mailbox once a turn of its own ends, and a message the lead
/// sends it starts another, so it runs, ends and runs again under one name.
struct ChatTeammateEvent: Equatable, Sendable {
    enum Kind: Equatable, Sendable {
        /// A teammate took this name; later records name that one.
        case spawned
        /// The lead sent it a message. It reads its mailbox once a turn
        /// ends, so a message sent while one runs starts the next.
        case messaged
        /// Its turn ended, done, failed or interrupted, and it waits on its
        /// mailbox.
        case idled(ChatBackgroundWorkItem.State)
        /// It was shut down, or stopped with every other.
        case stopped
        /// It wrote to the lead, which it does only while it runs.
        case wrote
    }

    /// The teammate's name; nil for a record about every teammate:
    /// `agents_killed`, or a message sent to `*`.
    var name: String?
    var kind: Kind
    /// Where the record starts.
    var offset: UInt64
    /// When it happened, on the Host's clock. An idle notification says
    /// when the teammate went idle, and its record can come after the lead
    /// has already sent the next message.
    var at: Date?
}

extension ChatBackgroundWorkItem {
    mutating func apply(_ end: ChatBackgroundWorkEnd) {
        state = end.state
        endOffset = end.offset
        endedAt = end.endedAt
        usage = end.usage
    }

    /// Follows a teammate through the `events` after its spawn, in the
    /// order they happened. Events already reflected change nothing, so a
    /// teammate carried from an earlier read follows the same events again.
    mutating func follow(_ events: [ChatTeammateEvent]) {
        guard kind == .teammate, let name = subtitle else { return }
        var mine = events.filter { ($0.name == nil || $0.name == name) && $0.offset > launchOffset }
        // A name is taken again only once its teammate has ended.
        let successor = mine.first { $0.kind == .spawned && $0.name == name }
        if let successor {
            mine = mine.filter { $0.offset < successor.offset }
        }
        for event in mine.sorted(by: { ($0.at ?? .distantPast, $0.offset) < ($1.at ?? .distantPast, $1.offset) }) {
            switch event.kind {
            case .spawned:
                break
            case .messaged:
                if state == .running {
                    if let at = event.at, at > launchedAt ?? .distantPast {
                        messagedWhileRunningAt = max(messagedWhileRunningAt ?? at, at)
                    }
                    continue
                }
                // A message sent before the end it follows woke nothing.
                if let at = event.at, let endedAt, at < endedAt { continue }
                runAgain(from: event.at)
            case .idled(let ended):
                guard end(ended, by: event) else { continue }
                // A message that waited for this end starts the next turn.
                if let message = messagedWhileRunningAt {
                    messagedWhileRunningAt = nil
                    runAgain(from: [message, event.at].compactMap(\.self).max())
                }
            case .stopped:
                guard end(.stopped, by: event) else { continue }
                messagedWhileRunningAt = nil
            case .wrote:
                guard state == .running, let at = event.at else { continue }
                lastActivityAt = [lastActivityAt, at].compactMap(\.self).max()
            }
        }
        if state == .running, let successor {
            state = .stopped
            endOffset = successor.offset
            endedAt = successor.at
            messagedWhileRunningAt = nil
        }
    }

    /// Ends the running turn with `event`, unless it is from before the
    /// turn started, which makes it the end of the one before.
    private mutating func end(_ ended: State, by event: ChatTeammateEvent) -> Bool {
        guard state == .running else { return false }
        if let at = event.at, let launchedAt, at < launchedAt { return false }
        state = ended
        endOffset = event.offset
        endedAt = event.at
        return true
    }

    private mutating func runAgain(from start: Date?) {
        state = .running
        launchedAt = start ?? launchedAt
        endOffset = nil
        endedAt = nil
        lastActivityAt = nil
        usage = nil
    }
}

/// Explicit links the transcript records to somewhere else.
struct ChatTranscriptLinks: Equatable, Sendable {
    /// Claude moved the session to a new working directory (`relocated`).
    var relocatedCwd: String?
    /// Claude continued the conversation in another session (`continued-in`).
    var continuedInSessionID: String?

    init(relocatedCwd: String? = nil, continuedInSessionID: String? = nil) {
        self.relocatedCwd = relocatedCwd
        self.continuedInSessionID = continuedInSessionID
    }
}

/// Lines the adapter could not use. Never fatal; counted for diagnostics.
struct ChatTranscriptDiagnostics: Equatable, Sendable {
    var invalidLines = 0
    var oversizedLines = 0
    var unknownRecordTypes: Set<String> = []

    init(invalidLines: Int = 0, oversizedLines: Int = 0, unknownRecordTypes: Set<String> = []) {
        self.invalidLines = invalidLines
        self.oversizedLines = oversizedLines
        self.unknownRecordTypes = unknownRecordTypes
    }
}

/// What an adapter produces from the lines it has been fed.
struct ChatTranscript: Equatable, Sendable {
    /// Display order, oldest first.
    var entries: [ChatEntry]
    /// The conversation's title, when the program records one.
    var title: String?
    var lastPrompt: String? = nil
    /// The model of the newest reply, when the program records one.
    var model: String? = nil
    /// The reasoning effort of the newest reply, when the program records one.
    var effort: String? = nil
    /// The program's own permission mode (Claude Code's `permissionMode`).
    var permissionMode: String? = nil
    /// True when the loaded lines need older history to be complete: the
    /// window does not start at the file's head, or the current branch's
    /// chain continues above it.
    var needsOlderHistory: Bool
    var pendingRequests: [ChatPendingRequest]
    var recordedPrompts: [ChatRecordedPrompt]
    var links: ChatTranscriptLinks
    var diagnostics: ChatTranscriptDiagnostics
    /// Background Work launched on the current branch of the loaded lines,
    /// in launch order.
    var backgroundWork: [ChatBackgroundWorkItem]
    /// Where the newest message the user sent starts, among the loaded
    /// lines.
    var latestPromptOffset: UInt64?
    /// Every end the loaded lines record, by the launching call's id,
    /// including ends of work launched above them. An end that names only
    /// a Claude Code background command's task is filed by that task's id.
    var backgroundWorkEnds: [String: ChatBackgroundWorkEnd]
    /// The first record among the loaded lines that stopped all Background
    /// Work, which ends work launched above them with no end of its own.
    var backgroundWorkStop: ChatBackgroundWorkEnd?
    /// Pending-count caps recorded at turn boundaries inside a tail window,
    /// retiring excess running work carried from above `windowStart`.
    var backgroundWorkTurnCaps: [ChatTurnPendingAllowance]
    /// What the loaded lines say about Claude Code teammates, in file
    /// order, which a teammate spawned above them follows too.
    var teammateEvents: [ChatTeammateEvent] = []
    /// The turns the loaded lines open, oldest first. Entries above the
    /// first belong to a turn opened above the loaded lines.
    var turns: [ChatTurn]
    /// How the turn opened above the loaded lines ended, when they close
    /// it before opening one of their own.
    var precedingTurnEnd: ChatTurnEnd?
    /// Entries that stand for something the loaded lines have not recorded
    /// yet, such as a queued prompt's waiting bubble. A later record shows
    /// it under another id, so the cache never keeps them.
    var unrecordedEntryIDs: Set<ChatEntryID>
    /// Antigravity CLI: the commands the turn still open at the end of the
    /// loaded lines sent to the background, oldest first, which Chat's Stop
    /// ends after its Esc (ADR 0024). The next prompt closes the turn and
    /// empties it.
    var openTurnBackgroundCommands: [ChatBackgroundCommand] = []
    /// Antigravity CLI: whether the loaded lines record native Swarm tools or
    /// board wakeups, which prompts the engine to follow `.system_generated/swarm`.
    var hasSwarmActivity = false
    var steps: ChatStepList? = nil
    var artifacts: [ChatArtifact] = []
    var expectedFrameLinkCount: Int? = nil

    init(
        entries: [ChatEntry] = [], title: String? = nil, needsOlderHistory: Bool = false,
        pendingRequests: [ChatPendingRequest] = [], recordedPrompts: [ChatRecordedPrompt] = [],
        links: ChatTranscriptLinks = ChatTranscriptLinks(),
        diagnostics: ChatTranscriptDiagnostics = ChatTranscriptDiagnostics(),
        backgroundWork: [ChatBackgroundWorkItem] = [], latestPromptOffset: UInt64? = nil,
        backgroundWorkEnds: [String: ChatBackgroundWorkEnd] = [:], backgroundWorkStop: ChatBackgroundWorkEnd? = nil,
        backgroundWorkTurnCaps: [ChatTurnPendingAllowance] = [],
        turns: [ChatTurn] = [], precedingTurnEnd: ChatTurnEnd? = nil,
        unrecordedEntryIDs: Set<ChatEntryID> = []
    ) {
        self.entries = entries
        self.title = title
        self.needsOlderHistory = needsOlderHistory
        self.pendingRequests = pendingRequests
        self.recordedPrompts = recordedPrompts
        self.links = links
        self.diagnostics = diagnostics
        self.backgroundWork = backgroundWork
        self.latestPromptOffset = latestPromptOffset
        self.backgroundWorkEnds = backgroundWorkEnds
        self.backgroundWorkStop = backgroundWorkStop
        self.backgroundWorkTurnCaps = backgroundWorkTurnCaps
        self.turns = turns
        self.precedingTurnEnd = precedingTurnEnd
        self.unrecordedEntryIDs = unrecordedEntryIDs
    }

    /// The entries a saved document keeps.
    var recordedEntries: [ChatEntry] {
        unrecordedEntryIDs.isEmpty ? entries : entries.filter { !unrecordedEntryIDs.contains($0.id) }
    }

    /// The Background Work Chat lists: everything still running, and what
    /// ended after the user's latest message. Without a message among the
    /// loaded lines, everything they hold came after it.
    var listedBackgroundWork: [ChatBackgroundWorkItem] {
        let prompt = latestPromptOffset ?? 0
        return backgroundWork.filter { $0.state == .running || ($0.endOffset ?? 0) > prompt }
    }

    /// What a saved conversation keeps to carry into a later window: what
    /// Chat lists, and every teammate, which a later message runs again.
    var savedBackgroundWork: [ChatBackgroundWorkItem] {
        let listed = Set(listedBackgroundWork.map(\.id))
        return backgroundWork.filter { listed.contains($0.id) || $0.kind == .teammate }
    }

    /// Puts work an earlier read listed, launched above `windowStart`, ahead
    /// of the work launched in the loaded lines, ending what they end. The
    /// earlier read's latest message stands when none is loaded.
    mutating func carryBackgroundWork(
        _ earlier: [ChatBackgroundWorkItem], launchedBefore windowStart: UInt64, latestPromptOffset earlierPrompt: UInt64?
    ) {
        let loaded = Set(backgroundWork.map(\.id))
        // A teammate found on the Host before its launch was loaded.
        let loadedAgents = Set(backgroundWork.compactMap { $0.kind == .teammate ? $0.taskID : nil })
        var carried = earlier.filter { item in
            item.launchOffset < windowStart && !loaded.contains(item.id)
                && !(item.kind == .teammate && item.taskID.map(loadedAgents.contains) == true)
        }.map { item in
            var item = item
            if item.kind == .teammate {
                item.follow(teammateEvents)
                return item
            }
            // A record that ends a command can name only its task.
            let end = backgroundWorkEnds[item.id] ?? item.taskID.flatMap { backgroundWorkEnds[$0] }
            if let end, end.offset > (item.endOffset ?? item.launchOffset) {
                // A later carrier restates a command's end, which came
                // when the first one did.
                let firstEndedAt = item.kind == .command && item.state == end.state ? item.endedAt : nil
                item.apply(end)
                item.endedAt = [firstEndedAt, item.endedAt].compactMap(\.self).min()
            } else if item.state == .running, item.kind != .command, let stop = backgroundWorkStop {
                // Claude Code's `agents_killed` says nothing of a command.
                item.apply(stop)
            }
            return item
        }
        for cap in backgroundWorkTurnCaps {
            let activeIndices = carried.indices.filter { index in
                let item = carried[index]
                guard item.kind == cap.kind else { return false }
                if item.state == .running { return true }
                return (item.endOffset ?? 0) > cap.end.offset
            }
            let excess = activeIndices.count - max(0, cap.carriedSlots)
            guard excess > 0 else { continue }
            var retired = 0
            for index in activeIndices where carried[index].state == .running {
                carried[index].apply(cap.end)
                retired += 1
                if retired == excess { break }
            }
        }
        backgroundWork = carried + backgroundWork
        if latestPromptOffset == nil { latestPromptOffset = earlierPrompt }
    }

    mutating func carryArtifacts(_ earlier: [ChatArtifact], before windowStart: UInt64) {
        let carried = earlier.filter { item in
            switch item.source {
            case .transcript:
                guard let offset = item.sourceOffset else { return true }
                return offset < windowStart
            case .sessionDirectory:
                return false
            }
        }
        guard !carried.isEmpty else { return }
        artifacts = ChatArtifactMerger.merge(transcript: artifacts, earlier: carried, directory: [])
    }
}

/// What an adapter needs to know beyond the lines.
struct ChatProjectionContext: Equatable, Sendable {
    /// Where the loaded window starts; 0 means the file's head is loaded.
    var windowStart: UInt64
    var activity: ChatAgentActivity
    /// Skill names the Host offers, so a Codex `$name` prompt can display as
    /// `/name` even when the file did not record a skill part.
    var skillNames: Set<String>

    var requiresIndependentInputSession: Bool

    init(
        windowStart: UInt64 = 0, activity: ChatAgentActivity = .unknown, skillNames: Set<String> = [],
        requiresIndependentInputSession: Bool = false
    ) {
        self.requiresIndependentInputSession = requiresIndependentInputSession
        self.windowStart = windowStart
        self.activity = activity
        self.skillNames = skillNames
    }
}

/// Turns one program's transcript lines into Chat entries.
///
/// The follower feeds complete lines only. A reducer keeps whatever it needs
/// to rebuild the projection; `transcript(_:)` is pure over that state, so a
/// caller may project as often as the Agent's activity changes.
protocol ChatTranscriptReducer: Sendable {
    /// Lines that follow everything fed so far, in file order.
    mutating func append(_ lines: [ChatLine])
    /// Lines that precede everything fed so far, in file order: an older
    /// history page.
    mutating func prepend(_ lines: [ChatLine])
    func transcript(_ context: ChatProjectionContext) -> ChatTranscript
    /// Names the transcript's format when the lines show one this reducer
    /// does not read, such as a Codex rollout from before the envelope
    /// format. Chat then explains instead of showing a partial conversation.
    var unsupportedFormat: String? { get }
    /// The output `line` holds for `tool`, decoded again for an expanded
    /// row. Nil when the line no longer holds that call, as after the file
    /// was rewritten.
    func output(of line: ChatLine, for tool: ChatToolActivity) -> ChatToolOutput?
}

extension ChatTranscriptReducer {
    var unsupportedFormat: String? { nil }

    func output(of line: ChatLine, for tool: ChatToolActivity) -> ChatToolOutput? { nil }
}
