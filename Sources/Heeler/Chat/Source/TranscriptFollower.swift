import Foundation

/// Follows one transcript file on the Host: opens at its tail, reads what the
/// Agent appends, pages backwards on request, and notices when the file was
/// rewritten in place or replaced. A look that finds more appended than one
/// poll reads, as after Chat was away, opens at the tail again, so the newest
/// records show at once and the ones skipped load as older history.
///
/// SFTP version 3 has no inode and whole-second modification times, so the
/// follower judges identity by content: the file's first bytes and the bytes
/// just before its read position. For a program that rewrites its first
/// bytes, `identity` reads the conversation they name instead. Offsets
/// advance by the bytes actually received, never by a reported length, and
/// a line is handed on only once its newline has arrived.
///
/// A value type: its owner runs one operation at a time and stores the
/// result, so at most one read per conversation is in flight.
struct TranscriptFollower: Sendable {
    struct Limits: Sendable, Equatable {
        /// How much of the file's end is read on open.
        var tailWindow = 1 << 20
        /// The largest single read; each runs under the transport deadline,
        /// sized so a 64 KiB/s cellular link finishes each chunk with headroom.
        var readChunk = 256 << 10
        /// The most one poll reads before handing lines on. A poll that
        /// finds more unread opens at the tail instead.
        var pollBudget = 2 << 20
        /// The first backward page; it doubles while a line does not fit.
        var olderPage = 512 << 10
        /// The largest backward page held in memory. Beyond it the start of a
        /// longer line is searched for without keeping its bytes.
        var maximumOlderPage = 8 << 20
        /// How far one request for older history reads back looking for the
        /// start of the oldest turn: a turn of many tool calls can span
        /// tens of MiB.
        var olderSearch = 32 << 20
        /// The largest page such a search reads at once.
        var olderSearchPage = 4 << 20
        /// The most one search the timeline makes by itself, as the reader
        /// nears the top, reads, for a program that bounds it; what lies
        /// further back loads when the user asks. Nil: the timeline's
        /// searches read as the user's do.
        var automaticOlderSearch: Int? = nil
        /// How far that search goes before older history is reported
        /// unreadable.
        var lineStartSearch = 64 << 20
        var sendReadBack = 32 << 20
        var anchorLength = 64
        /// How much of the file's start identifies it.
        var headLength = 4 << 10
        var lineCap = 8 << 20
        var prefixCap = 16 << 10
    }

    enum Change: Equatable, Sendable {
        case unchanged
        case appended([ChatLine])
        /// The file was rewritten in place (`replaced == false`) or is a
        /// different file (`replaced == true`). Everything delivered before is
        /// stale; the lines are a fresh tail window.
        case reset([ChatLine], replaced: Bool)
        case skippedAhead([ChatLine])
        /// The file is gone. The follower keeps its state; the owner keeps
        /// what it showed and looks for the file again.
        case missing
    }

    enum OlderPage: Equatable, Sendable {
        case lines([ChatLine])
        case headReached
        /// The line before the window is longer than the search allows.
        case unreadable
        case missing
        /// The bytes before the window changed; poll to reload.
        case rewritten
        /// The line before the window starts further back than the read's
        /// limit; it stays unread.
        case beyondLimit
    }

    /// Reads the conversation a file holds from its first bytes; nil when
    /// they name none.
    typealias Identity = @Sendable (Data) -> String?

    let path: String
    let limits: Limits
    /// Set for a program that rewrites the start of its file, such as a
    /// title slot or a header it fills in later; otherwise the bytes
    /// themselves identify the file.
    let identity: Identity?
    private(set) var framer: JSONLLineFramer
    /// The next byte to read.
    private(set) var readOffset: UInt64 = 0
    /// Where the earliest loaded line starts; 0 once the head is loaded, nil
    /// while a line longer than the tail window is still being skipped.
    private(set) var windowStart: UInt64?
    /// The size from the last look, used to tell whether more is waiting.
    private(set) var knownSize: UInt64?
    private(set) var modificationTime: UInt32?
    /// The file's first `headLength` bytes when it was opened.
    private(set) var head: Data?
    /// The bytes just before `readOffset`.
    private(set) var tailAnchor = Data()
    private(set) var isOpen = false
    /// Where the window started when the last request for older history
    /// began.
    private(set) var olderSearchEnd: UInt64?

    init(path: String, limits: Limits = Limits(), identity: Identity? = nil) {
        self.path = path
        self.limits = limits
        self.identity = identity
        framer = JSONLLineFramer(startOffset: 0, lineCap: limits.lineCap, prefixCap: limits.prefixCap)
    }

    /// Whether lines older than the window remain on the Host.
    var hasOlder: Bool { (windowStart ?? 0) > 0 }

    /// Whether the last look saw bytes this follower has not read yet.
    var hasUnreadRecords: Bool { knownSize.map { $0 > readOffset } ?? false }

    /// Reads the file's last `tailWindow` bytes. Nil when the file is gone.
    mutating func open(_ files: ChatHostFiles) async throws -> [ChatLine]? {
        try await open(files, preloadedStatus: nil, preloadedHead: nil)
    }

    /// Opens the file's tail, reusing `preloadedStatus` or `preloadedHead`
    /// when locating already read them.
    mutating func open(
        _ files: ChatHostFiles, preloadedStatus: RemoteFileStatus?, preloadedHead: Data?
    ) async throws -> [ChatLine]? {
        // Any failure below leaves the follower closed, so the next poll
        // reopens instead of continuing from a half-reset position.
        isOpen = false
        let resolvedStatus: RemoteFileStatus?
        if let preloadedStatus {
            resolvedStatus = preloadedStatus
        } else {
            resolvedStatus = try await files.status(path)
        }
        guard let status = resolvedStatus else { return nil }
        let size = status.size ?? 0
        let start = size > UInt64(limits.tailWindow) ? size - UInt64(limits.tailWindow) : 0
        framer = JSONLLineFramer(
            startOffset: start, dropsLeadingFragment: start > 0,
            lineCap: limits.lineCap, prefixCap: limits.prefixCap)
        readOffset = start
        windowStart = framer.deliveryStart
        tailAnchor = Data()
        modificationTime = status.modificationTime
        knownSize = size
        var capturedHead: Data? = (start == 0 && preloadedHead == nil) ? Data() : nil
        guard
            let lines = try await readForward(
                files, until: size, budget: limits.tailWindow, capturingHead: &capturedHead)
        else {
            return nil
        }
        let resolvedHead: Data?
        if let preloadedHead {
            resolvedHead = preloadedHead
        } else if let capturedHead {
            resolvedHead = capturedHead
        } else {
            resolvedHead = try await files.read(
                path: path, from: 0, to: UInt64(limits.headLength), chunk: limits.readChunk)
        }
        guard let head = resolvedHead else { return nil }
        self.head = head
        isOpen = true
        return lines
    }

    /// Resumes following at `readOffset` after confirming `head`, `tailAnchor`,
    /// and file size match a saved cache document, without re-reading the tail
    /// window body.
    static func confirmedFromCache(
        path: String,
        limits: Limits,
        identity: Identity?,
        status: RemoteFileStatus,
        head: Data,
        windowStart: UInt64,
        readOffset: UInt64,
        tailAnchor: Data
    ) -> TranscriptFollower {
        var follower = TranscriptFollower(path: path, limits: limits, identity: identity)
        follower.framer = JSONLLineFramer(
            startOffset: readOffset, dropsLeadingFragment: false,
            lineCap: limits.lineCap, prefixCap: limits.prefixCap)
        follower.readOffset = readOffset
        follower.windowStart = windowStart
        follower.knownSize = status.size ?? readOffset
        follower.modificationTime = status.modificationTime
        follower.head = head
        follower.tailAnchor = tailAnchor
        follower.isOpen = true
        return follower
    }

    /// One look at the file: a stat, then a read only when it changed.
    mutating func poll(_ files: ChatHostFiles) async throws -> Change {
        guard isOpen else { return try await reload(files) }
        guard let status = try await files.status(path) else { return .missing }
        if let size = status.size {
            knownSize = size
            if size < readOffset { return try await reload(files) }
            if size == readOffset {
                if status.modificationTime == modificationTime { return .unchanged }
                guard try await anchorStillMatches(files) else { return try await reload(files) }
                modificationTime = status.modificationTime
                return .unchanged
            }
            // Reading on would show the backlog page by page, oldest first,
            // before what the Agent is doing now.
            if size - readOffset > UInt64(limits.pollBudget) {
                let continuesRead = try await anchorStillMatches(files)
                let change = try await reload(files, status: status)
                guard continuesRead, case .reset(let lines, replaced: false) = change else { return change }
                return .skippedAhead(lines)
            }
        }
        let anchorLength = tailAnchor.count
        let anchorStart = readOffset - UInt64(anchorLength)
        let end = status.size ?? (readOffset + UInt64(limits.pollBudget))
        // Read the tail anchor and the newly appended bytes in a single SFTP
        // open/read/close round trip, requesting one extra byte past `end` so
        // the server reports EOF in the same RTT and avoids an extra FSTAT.
        let desired = end > anchorStart ? (end - anchorStart) + 1 : UInt64(anchorLength + 1)
        let firstMaxBytes = Int(
            min(
                UInt64(limits.readChunk),
                UInt64(anchorLength + limits.pollBudget),
                desired))
        let firstSlice = try await files.read(
            RemoteFileRange(path: path, offset: anchorStart, maxBytes: firstMaxBytes))
        guard let reported = firstSlice.length else { return .missing }
        knownSize = reported
        var initialNew = Data()
        if firstSlice.data.count >= anchorLength {
            guard firstSlice.data.prefix(anchorLength) == tailAnchor else {
                return try await reload(files)
            }
            initialNew = Data(firstSlice.data.dropFirst(anchorLength))
        } else {
            // A short read can return fewer bytes than the anchor without the
            // file having shrunk; read the remainder of the anchor before
            // concluding the file was rewritten.
            guard !firstSlice.data.isEmpty,
                tailAnchor.starts(with: firstSlice.data),
                let rest = try await files.read(
                    path: path,
                    from: anchorStart + UInt64(firstSlice.data.count),
                    to: readOffset,
                    chunk: limits.readChunk),
                firstSlice.data + rest == tailAnchor
            else {
                return try await reload(files)
            }
        }
        var next = self
        next.knownSize = reported
        var lines: [ChatLine] = []
        var remaining = limits.pollBudget
        if !initialNew.isEmpty {
            lines.append(contentsOf: next.framer.append(initialNew))
            next.readOffset += UInt64(initialNew.count)
            remaining -= initialNew.count
            next.remember(initialNew)
            if next.windowStart == nil { next.windowStart = next.framer.deliveryStart }
        }
        let targetEnd = max(end, reported)
        if next.readOffset < targetEnd, remaining > 0 {
            var noHead: Data? = nil
            guard
                let more = try await next.readForward(
                    files, until: targetEnd, budget: remaining, capturingHead: &noHead)
            else { return .missing }
            lines.append(contentsOf: more)
        }
        next.modificationTime = status.modificationTime
        self = next
        return lines.isEmpty ? .unchanged : .appended(lines)
    }

    /// Reads the lines just before the window, oldest first: at least
    /// `length` bytes when given, up to the largest page, and never more
    /// than `limit` bytes.
    mutating func loadOlder(_ files: ChatHostFiles, length: Int? = nil, limit: Int? = nil) async throws -> OlderPage {
        guard let end = windowStart, end > 0 else { return .headReached }
        guard limit.map({ $0 > 0 }) ?? true else { return .beyondLimit }
        let largest = UInt64(min(limits.maximumOlderPage, limit ?? .max))
        var pageLength = min(UInt64(max(limits.olderPage, length ?? 0)), largest)
        var page = Data()
        var start = end
        while true {
            // A grown page reads only the bytes it adds.
            let newStart = end > pageLength ? end - pageLength : 0
            guard
                let added = try await files.read(
                    path: path, from: newStart, to: start, chunk: limits.readChunk)
            else { return .missing }
            guard added.count == Int(start - newStart) else { return .rewritten }
            page = added + page
            start = newStart
            // `end` is a line start, so the byte before it ends a line.
            guard page.last == 0x0A else { return .rewritten }
            var pageFramer = JSONLLineFramer(
                startOffset: start, dropsLeadingFragment: start > 0,
                lineCap: limits.lineCap, prefixCap: limits.prefixCap)
            let lines = pageFramer.append(page)
            if start == 0 {
                windowStart = 0
                return .lines(lines)
            }
            if let first = pageFramer.deliveryStart, first < end {
                windowStart = first
                return .lines(lines)
            }
            if pageLength >= largest {
                // The search for a longer line's start reads past any limit.
                if limit != nil { return .beyondLimit }
                return try await loadLineLongerThanPage(files, before: end, searchedFrom: start)
            }
            pageLength = min(pageLength * 2, largest)
        }
    }

    // MARK: Reading

    /// Reads from `readOffset` toward `end`, at most `budget` bytes, feeding
    /// the framer. Nil when the file disappeared mid-read.
    private mutating func readForward(
        _ files: ChatHostFiles, until end: UInt64, budget: Int,
        capturingHead: inout Data?
    ) async throws -> [ChatLine]? {
        var lines: [ChatLine] = []
        var remaining = budget
        while readOffset < end, remaining > 0 {
            try Task.checkCancellation()
            let length = Int(min(UInt64(min(limits.readChunk, remaining)), end - readOffset))
            let slice = try await files.read(
                RemoteFileRange(path: path, offset: readOffset, maxBytes: length))
            guard let reported = slice.length else { return nil }
            knownSize = reported
            guard !slice.data.isEmpty else { break }
            if var head = capturingHead, head.count < limits.headLength {
                let needed = limits.headLength - head.count
                head.append(slice.data.prefix(needed))
                capturingHead = head
            }
            lines.append(contentsOf: framer.append(slice.data))
            readOffset += UInt64(slice.data.count)
            remaining -= slice.data.count
            remember(slice.data)
            if windowStart == nil { windowStart = framer.deliveryStart }
            if readOffset >= reported { break }
        }
        return lines
    }

    private mutating func remember(_ data: Data) {
        let length = limits.anchorLength
        if data.count >= length {
            tailAnchor = Data(data.suffix(length))
        } else {
            tailAnchor = Data((tailAnchor + data).suffix(length))
        }
    }

    private func anchorStillMatches(_ files: ChatHostFiles) async throws -> Bool {
        guard !tailAnchor.isEmpty else { return true }
        let start = readOffset - UInt64(tailAnchor.count)
        let bytes = try await files.read(path: path, from: start, to: readOffset, chunk: limits.readChunk)
        return bytes == tailAnchor
    }

    /// The file no longer continues what was read, or holds more past it than
    /// one poll reads. If it still holds the same conversation, it was edited
    /// in place (Claude rewrites a transcript to drop records, Oh My Pi
    /// rewrites its whole file) or grew; otherwise it is a different file
    /// under the same name. `status` is the look just taken, if any.
    private mutating func reload(_ files: ChatHostFiles, status: RemoteFileStatus? = nil) async throws -> Change {
        let previousHead = head
        guard let lines = try await open(files, preloadedStatus: status, preloadedHead: nil) else { return .missing }
        return .reset(lines, replaced: !Self.sameConversation(previousHead, head, identity: identity))
    }

    /// Whether two heads hold one conversation: by the names `identity`
    /// reads from them, or by their bytes when it cannot read both.
    static func sameConversation(_ a: Data?, _ b: Data?, identity: Identity?) -> Bool {
        if let identity, let a, let b, let first = identity(a), let second = identity(b) {
            return first == second
        }
        return sameStart(a, b)
    }

    /// Whether two heads agree over the bytes both have. A file read as
    /// empty either time identifies nothing.
    static func sameStart(_ a: Data?, _ b: Data?) -> Bool {
        guard let a, let b else { return false }
        let shared = min(a.count, b.count)
        return shared > 0 && a.prefix(shared) == b.prefix(shared)
    }

    /// The line ending at `end` began before the largest page. Searches
    /// backwards for its start without keeping its bytes, then hands it on
    /// truncated to its first `prefixCap` bytes, as the framer would.
    private mutating func loadLineLongerThanPage(
        _ files: ChatHostFiles, before end: UInt64, searchedFrom pageStart: UInt64
    ) async throws -> OlderPage {
        var searchEnd = pageStart
        var searched: UInt64 = 0
        var lineStart: UInt64?
        while lineStart == nil {
            if searchEnd == 0 {
                lineStart = 0
                break
            }
            guard searched < UInt64(limits.lineStartSearch) else { return .unreadable }
            let step = min(UInt64(limits.readChunk), searchEnd)
            let start = searchEnd - step
            guard
                let chunk = try await files.read(
                    path: path, from: start, to: searchEnd, chunk: limits.readChunk)
            else { return .missing }
            guard chunk.count == Int(step) else { return .rewritten }
            if let newline = chunk.lastIndex(of: 0x0A) {
                lineStart = start + UInt64(chunk.distance(from: chunk.startIndex, to: newline)) + 1
            }
            searchEnd = start
            searched += step
        }
        guard let lineStart else { return .unreadable }
        let length = Int(end - 1 - lineStart)
        guard
            let prefix = try await files.read(
                path: path, from: lineStart,
                to: lineStart + UInt64(min(limits.prefixCap, length)), chunk: limits.readChunk)
        else { return .missing }
        windowStart = lineStart
        return .lines([ChatLine(offset: lineStart, length: length, data: prefix)])
    }
}

extension TranscriptFollower: ChatTranscriptSource {
    var savedTailAnchor: Data? {
        isOpen && !tailAnchor.isEmpty ? tailAnchor : nil
    }

    var olderPageLengths: (first: Int, maximum: Int) {
        (limits.olderPage, limits.olderSearchPage)
    }

    var automaticOlderSearch: Int? { limits.automaticOlderSearch }

    mutating func beginOlderSearch() {
        olderSearchEnd = windowStart ?? 0
    }

    /// Spent once the window has moved back `olderSearch` bytes since the
    /// request began.
    var olderSearchExhausted: Bool {
        guard let end = olderSearchEnd else { return false }
        return end - min(end, windowStart ?? 0) >= UInt64(limits.olderSearch)
    }

    /// The line at the reference's offset, in the file it names or this
    /// one; nil when the file is gone or no longer that long there.
    func line(at reference: ChatOutputReference, files: ChatHostFiles) async throws -> ChatLine? {
        guard
            let data = try await files.read(
                path: reference.path ?? path, from: reference.offset,
                to: reference.offset + UInt64(reference.length), chunk: 256 << 10),
            data.count == reference.length
        else { return nil }
        return ChatLine(offset: reference.offset, data: data)
    }
}
