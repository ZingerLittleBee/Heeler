import Foundation
import HeelerCore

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
package struct TranscriptFollower: Sendable {
    package struct Limits: Sendable, Equatable {
        /// How much of the file's end is read on open.
        package var tailWindow = 1 << 20
        /// Each runs under the transport deadline, sized so a 64 KiB/s
        /// cellular link finishes each chunk with headroom.
        package var readChunk = 256 << 10
        /// The most one poll reads before handing lines on. A poll that
        /// finds more unread opens at the tail instead.
        package var pollBudget = 2 << 20
        package var skimmedPoll = 64 << 10
        /// The first backward page; it doubles while a line does not fit.
        package var olderPage = 512 << 10
        /// The largest backward page held in memory. Beyond it the start of a
        /// longer line is searched for without keeping its bytes.
        package var maximumOlderPage = 8 << 20
        /// How far one request for older history reads back looking for the
        /// start of the oldest turn: a turn of many tool calls can span
        /// tens of MiB.
        package var olderSearch = 32 << 20
        /// The largest page such a search reads at once.
        package var olderSearchPage = 4 << 20
        /// The most one search the timeline makes by itself, as the reader
        /// nears the top, reads, for a program that bounds it; what lies
        /// further back loads when the user asks. Nil: the timeline's
        /// searches read as the user's do.
        package var automaticOlderSearch: Int? = nil
        package var latestPromptSearch: Int? = 4 << 20
        /// How far that search goes before older history is reported
        /// unreadable.
        package var lineStartSearch = 64 << 20
        package var sendReadBack = 32 << 20
        package var anchorLength = 64
        /// How much of the file's start identifies it.
        package var headLength = 4 << 10
        package var lineCap = 8 << 20
        package var prefixCap = 16 << 10
        package var skim: HostTranscriptSkim.Profile?

        package init(
            tailWindow: Int = 1 << 20,
            readChunk: Int = 256 << 10,
            pollBudget: Int = 2 << 20,
            skimmedPoll: Int = 64 << 10,
            olderPage: Int = 512 << 10,
            maximumOlderPage: Int = 8 << 20,
            olderSearch: Int = 32 << 20,
            olderSearchPage: Int = 4 << 20,
            automaticOlderSearch: Int? = nil,
            latestPromptSearch: Int? = 4 << 20,
            lineStartSearch: Int = 64 << 20,
            sendReadBack: Int = 32 << 20,
            anchorLength: Int = 64,
            headLength: Int = 4 << 10,
            lineCap: Int = 8 << 20,
            prefixCap: Int = 16 << 10,
            skim: HostTranscriptSkim.Profile? = nil
        ) {
            self.tailWindow = tailWindow
            self.readChunk = readChunk
            self.pollBudget = pollBudget
            self.skimmedPoll = skimmedPoll
            self.olderPage = olderPage
            self.maximumOlderPage = maximumOlderPage
            self.olderSearch = olderSearch
            self.olderSearchPage = olderSearchPage
            self.automaticOlderSearch = automaticOlderSearch
            self.latestPromptSearch = latestPromptSearch
            self.lineStartSearch = lineStartSearch
            self.sendReadBack = sendReadBack
            self.anchorLength = anchorLength
            self.headLength = headLength
            self.lineCap = lineCap
            self.prefixCap = prefixCap
            self.skim = skim
        }
    }

    package enum Change: Equatable, Sendable {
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

    package enum OlderPage: Equatable, Sendable {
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
    package typealias Identity = @Sendable (Data) -> String?

    package let path: String
    package let limits: Limits
    /// Set for a program that rewrites the start of its file, such as a
    /// title slot or a header it fills in later; otherwise the bytes
    /// themselves identify the file.
    package let identity: Identity?
    package private(set) var framer: JSONLLineFramer
    /// The next byte to read.
    package private(set) var readOffset: UInt64 = 0
    /// Where the earliest loaded line starts; 0 once the head is loaded, nil
    /// while a line longer than the tail window is still being skipped.
    package private(set) var windowStart: UInt64?
    /// The size from the last look, used to tell whether more is waiting.
    package private(set) var knownSize: UInt64?
    package private(set) var modificationTime: UInt32?
    /// The file's first `headLength` bytes when it was opened.
    package private(set) var head: Data?
    /// The bytes just before `readOffset`.
    package private(set) var tailAnchor = Data()
    package private(set) var isOpen = false
    /// Where the window started when the last request for older history
    /// began.
    package private(set) var olderSearchEnd: UInt64?
    package private(set) var skims: Bool?
    package private(set) var skimmedFirstLine: Data?

    package init(path: String, limits: Limits = Limits(), identity: Identity? = nil, skims: Bool? = nil) {
        self.path = path
        self.limits = limits
        self.identity = identity
        self.skims = skims
        framer = JSONLLineFramer(startOffset: 0, lineCap: limits.lineCap, prefixCap: limits.prefixCap)
    }

    package static func reading(_ path: String, before end: UInt64, limits: Limits) -> TranscriptFollower {
        var follower = TranscriptFollower(path: path, limits: limits)
        follower.windowStart = end
        return follower
    }

    /// Whether lines older than the window remain on the Host.
    package var hasOlder: Bool { (windowStart ?? 0) > 0 }

    /// Whether the last look saw bytes this follower has not read yet.
    package var hasUnreadRecords: Bool { knownSize.map { $0 > readOffset } ?? false }

    /// Reads the file's last `tailWindow` bytes. Nil when the file is gone.
    package mutating func open(_ files: ChatHostFiles) async throws -> [ChatLine]? {
        try await open(files, preloadedStatus: nil, preloadedHead: nil)
    }

    /// Opens the file's tail, reusing `preloadedStatus` or `preloadedHead`
    /// when locating already read them.
    package mutating func open(
        _ files: ChatHostFiles, preloadedStatus: RemoteFileStatus?, preloadedHead: Data?
    ) async throws -> [ChatLine]? {
        // Any failure below leaves the follower closed, so the next poll
        // reopens instead of continuing from a half-reset position.
        isOpen = false
        skimmedFirstLine = nil
        var status = preloadedStatus
        if skims != false, limits.skim != nil, files.skimTranscript != nil {
            if status == nil { status = try await files.status(path) }
            guard let status else { return nil }
            switch try await openSkimmed(files, status: status, preloadedHead: preloadedHead) {
            case .opened(let lines): return lines
            case .missing: return nil
            case .unavailable: break
            }
        }
        var head = preloadedHead
        var tail = Data()
        switch try await files.readHeadAndTail?(
            path, preloadedHead == nil ? limits.headLength : 0, limits.tailWindow, nil)
        {
        case .found(let found):
            status = found.status
            head = preloadedHead ?? found.head
            tail = found.tail
        case .missing: return nil
        case .unsupported, nil:
            if status == nil { status = try await files.status(path) }
        }
        guard let status else { return nil }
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
        var lines = tail.isEmpty ? [] : take(tail)
        var capturedHead: Data? = (start == 0 && head == nil) ? Data() : nil
        guard
            let rest = try await readForward(
                files, until: size, budget: limits.tailWindow - tail.count, capturingHead: &capturedHead)
        else {
            return nil
        }
        lines.append(contentsOf: rest)
        head = head ?? capturedHead
        if head == nil {
            head = try await files.read(
                path: path, from: 0, to: UInt64(limits.headLength), chunk: limits.readChunk)
        }
        guard let head else { return nil }
        self.head = head
        isOpen = true
        return lines
    }

    private enum SkimmedOpen {
        case opened([ChatLine])
        case missing
        case unavailable
    }

    private mutating func openSkimmed(
        _ files: ChatHostFiles, status: RemoteFileStatus, preloadedHead: Data?
    ) async throws -> SkimmedOpen {
        guard skims != false, var profile = limits.skim, let skim = files.skimTranscript, let size = status.size,
            size > 0
        else { return .unavailable }
        profile.outputLimit = min(profile.outputLimit, profile.tailOutputLimit)
        let region = Self.tailRegion(limits, profile)
        let request = HostTranscriptSkim.Request(
            path: path, start: size > region ? size - region : 0, end: size, profile: profile, isTail: true,
            anchorLength: limits.anchorLength, headLength: preloadedHead == nil ? limits.headLength : 0)
        let page: HostTranscriptSkim.Page
        do {
            page = try await skim(request)
        } catch TransportError.hostFeatureUnavailable {
            skims = false
            return .unavailable
        } catch HostTranscriptSkim.Failure.unusable {
            return .unavailable
        }
        switch page {
        case .missing:
            return .missing
        case .rewritten, .noLineStart:
            return .unavailable
        case .lines(let window):
            guard let head = preloadedHead ?? window.head else { return .unavailable }
            adopt(window, size: size, modificationTime: status.modificationTime, head: head)
            return .opened(window.lines)
        }
    }

    private static func tailRegion(_ limits: Limits, _ profile: HostTranscriptSkim.Profile) -> UInt64 {
        min(UInt64(limits.tailWindow) * UInt64(max(profile.pageScale, 1)), UInt64(profile.maximumPage))
    }

    private mutating func adopt(
        _ window: HostTranscriptSkim.Window, size: UInt64, modificationTime: UInt32?, head: Data
    ) {
        skims = true
        framer = JSONLLineFramer(
            startOffset: window.end, dropsLeadingFragment: false,
            lineCap: limits.lineCap, prefixCap: limits.prefixCap)
        readOffset = window.end
        windowStart = window.first
        tailAnchor = window.anchor ?? Data()
        skimmedFirstLine = window.firstLine
        self.modificationTime = modificationTime
        knownSize = size
        self.head = head
        isOpen = true
    }

    package enum FoundOpen: Sendable {
        case opened(TranscriptFollower, [ChatLine])
        case unchanged(size: UInt64, modificationTime: UInt32?, head: Data, anchor: Data?)
        case notFound
        case unsupported
    }

    package static func openFirstFound(
        _ files: ChatHostFiles, paths: [String], limits: Limits, identity: Identity?, probe: String,
        probeLimit: Int, knownSize: UInt64? = nil, accepts: @Sendable (Data) -> Bool
    ) async throws -> FoundOpen {
        guard let first = paths.first else { return .notFound }
        guard var profile = limits.skim, let skim = files.skimTranscript else { return .unsupported }
        profile.outputLimit = min(profile.outputLimit, profile.tailOutputLimit)
        let request = HostTranscriptSkim.Request(
            path: first, start: 0, end: 0, profile: profile, isTail: true, anchorLength: limits.anchorLength,
            headLength: limits.headLength,
            lookup: HostTranscriptSkim.Lookup(
                alternatives: Array(paths.dropFirst()), region: tailRegion(limits, profile), probe: probe,
                probeLimit: probeLimit, knownSize: knownSize))
        let page: HostTranscriptSkim.Page
        do {
            page = try await skim(request)
        } catch TransportError.hostFeatureUnavailable {
            return .unsupported
        } catch HostTranscriptSkim.Failure.unusable {
            return .notFound
        }
        guard case .lines(let window) = page, let found = window.found, paths.indices.contains(found.index),
            let head = window.head, accepts(found.probe ?? head)
        else { return .notFound }
        if window.lines.isEmpty {
            return .unchanged(
                size: found.size, modificationTime: found.modificationTime, head: head, anchor: window.anchor)
        }
        var follower = TranscriptFollower(path: paths[found.index], limits: limits, identity: identity)
        follower.adopt(window, size: found.size, modificationTime: found.modificationTime, head: head)
        return .opened(follower, window.lines)
    }

    /// Resumes following at `readOffset` after confirming `head`, `tailAnchor`,
    /// and file size match a saved cache document, without re-reading the tail
    /// window body.
    package static func confirmedFromCache(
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
    package mutating func poll(_ files: ChatHostFiles) async throws -> Change {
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
            if let change = try await pollSkimmed(files, size: size, modificationTime: status.modificationTime) {
                return change
            }
        }
        let anchorLength = tailAnchor.count
        let anchorStart = readOffset - UInt64(anchorLength)
        let end = status.size ?? (readOffset + UInt64(limits.pollBudget))
        let desired = end > anchorStart ? end - anchorStart : UInt64(anchorLength)
        let firstMaxBytes = Int(
            min(
                UInt64(limits.readChunk),
                UInt64(anchorLength + limits.pollBudget),
                desired))
        let firstSlice = try await files.read(
            RemoteFileRange(
                path: path, offset: anchorStart, maxBytes: firstMaxBytes,
                skipFileSize: status.size != nil))
        guard let reportedLength = firstSlice.length else { return .missing }
        let reported = status.size.map { max($0, reportedLength) } ?? reportedLength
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
            lines.append(contentsOf: next.take(initialNew))
            remaining -= initialNew.count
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

    private mutating func pollSkimmed(
        _ files: ChatHostFiles, size: UInt64, modificationTime: UInt32?
    ) async throws -> Change? {
        guard skims != false, size - readOffset > UInt64(limits.skimmedPoll), framer.deliveryStart != nil,
            !tailAnchor.isEmpty, var profile = limits.skim, let skim = files.skimTranscript
        else { return nil }
        let start = framer.processedEnd
        profile.outputLimit = Int(size - start) * 2
        let request = HostTranscriptSkim.Request(
            path: path, start: start, end: size, profile: profile, isTail: true, anchorLength: limits.anchorLength,
            continuation: HostTranscriptSkim.Continuation(anchor: tailAnchor, anchorEnd: readOffset))
        let page: HostTranscriptSkim.Page
        do {
            page = try await skim(request)
        } catch TransportError.hostFeatureUnavailable {
            skims = false
            return nil
        } catch HostTranscriptSkim.Failure.unusable {
            return nil
        }
        guard case .lines(let window) = page, window.first == start, let anchor = window.anchor, let head else {
            return nil
        }
        let windowStart = windowStart
        let skimmedFirstLine = skimmedFirstLine
        adopt(window, size: size, modificationTime: modificationTime, head: head)
        self.windowStart = windowStart
        self.skimmedFirstLine = skimmedFirstLine
        tailAnchor = anchor
        let lines = window.lines.filter { $0.length > 0 }
        return lines.isEmpty ? .unchanged : .appended(lines)
    }

    /// Reads the lines just before the window, oldest first: at least
    /// `length` bytes when given, up to the largest page, and never more
    /// than `limit` bytes.
    package mutating func loadOlder(_ files: ChatHostFiles, length: Int? = nil, limit: Int? = nil) async throws -> OlderPage {
        guard let end = windowStart, end > 0 else { return .headReached }
        guard limit.map({ $0 > 0 }) ?? true else { return .beyondLimit }
        if skims != false, let profile = limits.skim, let skim = files.skimTranscript {
            do {
                let page = try await loadSkimmed(skim, profile: profile, before: end, length: length, limit: limit)
                skims = true
                return page
            } catch TransportError.hostFeatureUnavailable {
                skims = false
            } catch HostTranscriptSkim.Failure.unusable {}
        }
        let largest = UInt64(min(limits.maximumOlderPage, limit ?? .max))
        var pageLength = min(UInt64(max(limits.olderPage, length ?? 0)), largest)
        var page = Data()
        var start = end
        while true {
            // A grown page reads only the bytes it adds.
            let newStart = end > pageLength ? end - pageLength : 0
            guard
                let added = try await files.read(
                    path: path, from: newStart, to: start, chunk: limits.maximumOlderPage,
                    bytesInFlight: .max)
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

    private mutating func loadSkimmed(
        _ skim: @Sendable (HostTranscriptSkim.Request) async throws -> HostTranscriptSkim.Page,
        profile: HostTranscriptSkim.Profile, before end: UInt64, length: Int?, limit: Int?
    ) async throws -> OlderPage {
        let scale = UInt64(max(profile.pageScale, 1))
        let ceiling = limit.map { UInt64($0) * scale } ?? .max
        let requested = UInt64(max(length ?? limits.olderPage, limits.olderPage)) * scale
        var pageLength = min(requested, UInt64(profile.maximumPage), ceiling)
        while true {
            try Task.checkCancellation()
            let start = end > pageLength ? end - pageLength : 0
            switch try await skim(HostTranscriptSkim.Request(path: path, start: start, end: end, profile: profile)) {
            case .lines(let window):
                windowStart = window.first
                return .lines(window.lines)
            case .noLineStart:
                guard start > 0 else { return .unreadable }
                let search = min(UInt64(limits.lineStartSearch), ceiling)
                guard pageLength < search else { return pageLength >= ceiling ? .beyondLimit : .unreadable }
                pageLength = min(pageLength * 2, search)
            case .rewritten:
                return .rewritten
            case .missing:
                return .missing
            }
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
            lines.append(contentsOf: take(slice.data))
            remaining -= slice.data.count
            if readOffset >= reported { break }
        }
        return lines
    }

    private mutating func take(_ data: Data) -> [ChatLine] {
        let lines = framer.append(data)
        readOffset += UInt64(data.count)
        remember(data)
        if windowStart == nil { windowStart = framer.deliveryStart }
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
    package static func sameConversation(_ a: Data?, _ b: Data?, identity: Identity?) -> Bool {
        if let identity, let a, let b, let first = identity(a), let second = identity(b) {
            return first == second
        }
        return sameStart(a, b)
    }

    /// Whether two heads agree over the bytes both have. A file read as
    /// empty either time identifies nothing.
    package static func sameStart(_ a: Data?, _ b: Data?) -> Bool {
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
    package var savedTailAnchor: Data? {
        isOpen && !tailAnchor.isEmpty ? tailAnchor : nil
    }

    package var olderPageLengths: (first: Int, maximum: Int) {
        (limits.olderPage, limits.olderSearchPage)
    }

    package var automaticOlderSearch: Int? { limits.automaticOlderSearch }

    package var latestPromptSearch: Int? { limits.latestPromptSearch }

    package mutating func beginOlderSearch() {
        olderSearchEnd = windowStart ?? 0
    }

    /// Spent once the window has moved back `olderSearch` bytes since the
    /// request began.
    package var olderSearchExhausted: Bool {
        guard let end = olderSearchEnd else { return false }
        let search = skims == true ? limits.skim?.search ?? limits.olderSearch : limits.olderSearch
        return end - min(end, windowStart ?? 0) >= UInt64(search)
    }

    /// The line at the reference's offset, in the file it names or this
    /// one; nil when the file is gone or no longer that long there.
    package func line(at reference: ChatOutputReference, files: ChatHostFiles) async throws -> ChatLine? {
        guard
            let data = try await files.read(
                path: reference.path ?? path, from: reference.offset,
                to: reference.offset + UInt64(reference.length), chunk: 256 << 10),
            data.count == reference.length
        else { return nil }
        return ChatLine(offset: reference.offset, data: data)
    }
}
