import Foundation
import HeelerCore

package struct AgySwarmFollower: Sendable {
    package struct Limits: Sendable, Equatable {
        package var firstPage = 256 << 10
        package var page = 1 << 20
        package var smallestPage = 64 << 10
        package var memberTail = 64 << 10
        package var wideMemberTail = 128 << 10
        package var tailMembers = 8
        package var tailBytes = 512 << 10
        package var waitingInterval: TimeInterval = 10
        package var failureGrace: TimeInterval = 60
        package var scanRetryInterval: TimeInterval = 60
        package var scanFailuresBeforeTails = 2
        package var maximumPasses = 96

        package init() {}
    }

    private enum Slot: Sendable {
        case roster
        case board
        case olderBoard
        case events
        case olderEvents
        case own
        case member(String)
        case compactProbe(String)
    }

    private struct RosterMark: Sendable {
        var size: UInt64
        var modified: UInt32?
        var fingerprint: String?
    }

    private struct Trouble: Sendable {
        var since: Date
        var last: Date
        var isPermanent: Bool
    }

    private struct Scanned {
        var progressed = false
        var trouble: Bool?

        mutating func note(isPermanent: Bool) {
            trouble = trouble == true || isPermanent
        }
    }

    private enum Fault: Error {
        case tooLarge
        case unreadable
    }

    private enum Feed {
        case board
        case events
    }

    private enum Outcome {
        case done
        case stopped
        case failed(isPermanent: Bool)
    }

    private struct Piece {
        var lines: [ChatLine]
        var first: UInt64
        var cursor: AgySwarmRecord.Cursor
        var isWhole: Bool
        var hasLater: Bool
        var bytes: Int
    }

    private static let shortestSkew: TimeInterval = 5
    private static let longestLine = 8 << 20
    private static let readChunk = 256 << 10

    private var record: AgySwarmRecord?
    private var rosterMark: RosterMark?
    private var pageScale = 0
    private var scanFailures = 0
    private var nextScanAt: Date?
    private var trouble: Trouble?
    private var lastReadAt: Date?
    private var lastLookAt: Date?
    private var answered: AgySwarmEvidence?
    private var clockSkew: TimeInterval = 0
    package private(set) var hintedMembers: Set<String> = []

    package init() {}

    package mutating func look(
        root: String, coordinatorID rawCoordinatorID: String, files: ChatHostFiles, limits: Limits = Limits(),
        now: @Sendable () -> Date, isCancellation: (any Error) -> Bool
    ) async -> AgySwarmEvidence? {
        guard let coordinatorID = ConversationReference.canonicalUUID(rawCoordinatorID),
            let directory = Self.swarmDirectory(in: root, coordinatorID: coordinatorID)
        else {
            self = AgySwarmFollower()
            return nil
        }
        if record?.root != root || record?.coordinatorID != coordinatorID {
            self = AgySwarmFollower()
            record = AgySwarmRecord(root: root, coordinatorID: coordinatorID)
        }
        let start = now()
        let outcome: Outcome
        do {
            if record?.hasRoster != true {
                guard try await files.status(RemoteFilePath.join(directory, "members.json")) != nil else {
                    trouble = nil
                    return nil
                }
            }
            outcome = try await read(
                directory: directory, files: files, limits: limits, start: start, now: now,
                isCancellation: isCancellation)
        } catch {
            if isCancellation(error) { return nil }
            outcome = .failed(isPermanent: Self.isRefusal(error))
        }
        let end = now()
        lastLookAt = start
        switch outcome {
        case .done:
            trouble = nil
            lastReadAt = end
            record?.noteFinalReads(since: start)
        case .stopped:
            return nil
        case .failed(let isPermanent):
            note(isPermanent: isPermanent, at: end, grace: limits.failureGrace)
        }
        return answer(at: end, grace: limits.failureGrace)
    }

    private mutating func answer(at date: Date, grace: TimeInterval) -> AgySwarmEvidence? {
        let reading = self.reading(at: date, grace: grace)
        guard var record else { return nil }
        guard record.isPresentable else {
            if var last = answered {
                last.reading = reading
                return last
            }
            guard case .failed = reading else { return nil }
            return AgySwarmEvidence(swarmID: record.coordinatorID, reading: reading, clockSkew: clockSkew)
        }
        let evidence = record.evidence(reading: reading, clockSkew: clockSkew)
        hintedMembers = record.membersAwaitingApproval()
        self.record = record
        answered = evidence
        return evidence
    }

    private func reading(at date: Date, grace: TimeInterval) -> AgySwarmEvidence.Reading {
        let lastRead = lastReadAt.map { $0.addingTimeInterval(clockSkew) }
        if let trouble, trouble.isPermanent || date.timeIntervalSince(trouble.since) >= grace {
            return .failed(lastReadAt: lastRead)
        }
        return lastReadAt == nil ? .waiting : .current
    }

    private mutating func note(isPermanent: Bool, at date: Date, grace: TimeInterval) {
        if var known = trouble, date.timeIntervalSince(known.last) < grace {
            known.last = date
            known.isPermanent = isPermanent
            trouble = known
        } else {
            trouble = Trouble(since: date, last: date, isPermanent: isPermanent)
        }
    }

    private mutating func noteHostTime(from low: TimeInterval, to high: TimeInterval) {
        guard clockSkew < low - Self.shortestSkew || clockSkew > high + Self.shortestSkew else { return }
        let isNarrow = high - low <= 2 * Self.shortestSkew
        let next = isNarrow ? (low + high) / 2 : clockSkew < low ? low : high
        clockSkew = abs(next) < Self.shortestSkew ? 0 : next.rounded()
    }

    private mutating func read(
        directory: String, files: ChatHostFiles, limits: Limits, start: Date, now: @Sendable () -> Date,
        isCancellation: (any Error) -> Bool
    ) async throws -> Outcome {
        if let scan = files.scanSwarm, nextScanAt.map({ start >= $0 }) ?? true {
            do {
                let outcome = try await scanAll(scan, directory: directory, limits: limits, now: now)
                scanFailures = 0
                nextScanAt = nil
                return outcome
            } catch {
                if isCancellation(error) { return .stopped }
                switch error {
                case TransportError.hostFeatureUnavailable:
                    break
                case TransportError.hostFileTimedOut:
                    pageScale = min(pageScale + 1, 2)
                    scanFailures += 1
                    guard scanFailures > limits.scanFailuresBeforeTails else { return .failed(isPermanent: false) }
                    nextScanAt = now().addingTimeInterval(limits.scanRetryInterval)
                case is HostSwarmScan.Failure:
                    scanFailures += 1
                    if scanFailures > limits.scanFailuresBeforeTails {
                        nextScanAt = now().addingTimeInterval(limits.scanRetryInterval)
                    }
                default:
                    return .failed(isPermanent: false)
                }
            }
        }
        return try await tailAll(
            directory: directory, files: files, limits: limits, now: now, isCancellation: isCancellation)
    }

    // MARK: One pass on the Host

    private mutating func scanAll(
        _ scan: @Sendable (HostSwarmScan.Request) async throws -> HostSwarmScan.Page, directory: String,
        limits: Limits, now: @Sendable () -> Date
    ) async throws -> Outcome {
        var trouble: Bool?
        var isFirst = true
        var pending: [String] = []
        for _ in 0..<limits.maximumPasses {
            guard let record else { return .stopped }
            if isFirst { pending = record.followed().map(\.id) }
            let slots = self.slots(in: record, isFirst: isFirst, pending: &pending)
            guard !slots.isEmpty else { break }
            let entries = slots.compactMap { entry(for: $0, in: record, directory: directory, limits: limits) }
            guard entries.count == slots.count else { return .failed(isPermanent: true) }
            let sent = now()
            let page = try await scan(HostSwarmScan.Request(entries: entries))
            let received = now()
            noteHostTime(
                from: page.hostTime.timeIntervalSince(received), to: page.hostTime.timeIntervalSince(sent) + 1)
            let result = apply(page, to: slots, at: received)
            if let refused = result.trouble { trouble = trouble == true || refused }
            guard result.progressed || !pending.isEmpty else { break }
            isFirst = false
        }
        if let trouble { return .failed(isPermanent: trouble) }
        return .done
    }

    private func slots(in record: AgySwarmRecord, isFirst: Bool, pending: inout [String]) -> [Slot] {
        var slots: [Slot] = []
        if isFirst {
            slots = [.roster, .board, .events, .own]
        } else {
            if record.board.hasLater || !record.board.isRead { slots.append(.board) }
            if record.events.hasLater || !record.events.isRead { slots.append(.events) }
            if record.own?.needsReading == true { slots.append(.own) }
        }
        if record.board.isRead, record.board.hasEarlier { slots.append(.olderBoard) }
        if record.events.isRead, record.events.hasEarlier { slots.append(.olderEvents) }
        if !isFirst {
            let unread = record.followed().map(\.id).filter { record.transcripts[$0]?.needsReading == true }
            for id in unread where !pending.contains(id) { pending.append(id) }
        }
        let batch = pending.prefix(HostSwarmScan.maximumMembers)
        pending.removeFirst(batch.count)
        for id in batch {
            slots.append(.member(id))
            if record.transcripts[id]?.usesFull == true { slots.append(.compactProbe(id)) }
        }
        return slots
    }

    private func entry(
        for slot: Slot, in record: AgySwarmRecord, directory: String, limits: Limits
    ) -> HostSwarmScan.Entry? {
        let page = max(limits.page >> (2 * pageScale), limits.smallestPage)
        let firstPage = max(limits.firstPage >> (2 * pageScale), limits.smallestPage)
        let boardPath = RemoteFilePath.join(directory, "board.jsonl")
        let eventsPath = AgySwarmFollower.fullTranscriptPath(in: record.root, conversationID: record.coordinatorID)
        switch slot {
        case .roster:
            return .roster(
                path: RemoteFilePath.join(directory, "members.json"), size: rosterMark?.size ?? 0,
                modified: rosterMark?.modified, fingerprint: rosterMark?.fingerprint)
        case .board:
            return .board(
                path: boardPath, cursor: record.board.cursor, limit: record.board.cursor == nil ? firstPage : page,
                textCap: HostSwarmScan.lineCap)
        case .olderBoard:
            return .olderBoard(
                path: boardPath, end: record.board.first, limit: page,
                textCap: record.isTextHeavy ? AgySwarmRecord.cutText : HostSwarmScan.lineCap)
        case .events:
            return eventsPath.map { .events(path: $0, cursor: record.events.cursor, limit: firstPage) }
        case .olderEvents:
            return eventsPath.map { .olderEvents(path: $0, end: record.events.first, limit: page) }
        case .own:
            return record.own.map { .member(path: $0.path, cursor: $0.nextCursor, isCoordinator: true) }
        case .member(let id):
            return record.transcripts[id].map {
                .member(path: $0.path, cursor: $0.nextCursor, isCoordinator: false)
            }
        case .compactProbe(let id):
            return record.transcripts[id].map { .member(path: $0.compactPath, cursor: nil, isCoordinator: false) }
        }
    }

    private mutating func apply(_ page: HostSwarmScan.Page, to slots: [Slot], at date: Date) -> Scanned {
        var result = Scanned()
        guard var record else { return result }
        let decoder = JSONDecoder()
        let boardStart = record.board.first
        let eventsStart = record.events.first
        for (index, slot) in slots.enumerated() {
            let answer = page.answers[index]
            switch slot {
            case .roster:
                switch answer {
                case .roster(let roster)?:
                    let isSettled = roster.modified.map { Int64($0) + 2 <= Int64(page.hostTime.timeIntervalSince1970) }
                    if let data = roster.data {
                        guard let raw = AgySwarmParser.parseRoster(data) else {
                            result.note(isPermanent: false)
                            continue
                        }
                        record.apply(roster: raw)
                    }
                    rosterMark = RosterMark(
                        size: roster.size, modified: isSettled == true ? roster.modified : nil,
                        fingerprint: roster.fingerprint)
                    result.progressed = true
                case .refused(let code)?:
                    result.note(isPermanent: Self.isRefusal(code))
                default:
                    break
                }
            case .board, .olderBoard:
                let isOlder = if case .olderBoard = slot { true } else { false }
                switch answer {
                case .board(let board)?:
                    guard !isOlder || record.board.first == boardStart else { continue }
                    let wasRead = record.board.isRead
                    take(board, isOlder: isOlder, decoder: decoder, into: &record)
                    if !board.lines.isEmpty || !wasRead || board.isWhole { result.progressed = true }
                case .refused(let code)?:
                    if code == HostSwarmScan.missingCode, record.board.cursor == nil {
                        if !record.board.isRead { result.progressed = true }
                        record.board = AgySwarmRecord.Paged(isRead: true)
                    } else {
                        result.note(isPermanent: Self.isRefusal(code))
                    }
                default:
                    if !isOlder { record.board.hasLater = false }
                }
            case .events, .olderEvents:
                let isOlder = if case .olderEvents = slot { true } else { false }
                switch answer {
                case .events(let events)?:
                    guard !isOlder || record.events.first == eventsStart else { continue }
                    let steps = Self.steps(events.rows, decoder: decoder)
                    take(events, steps: steps, isOlder: isOlder, into: &record)
                    result.progressed = true
                case .refused(let code)?:
                    if code == HostSwarmScan.missingCode, record.events.cursor == nil {
                        if !record.events.isRead { result.progressed = true }
                        record.events = AgySwarmRecord.Paged(isRead: true)
                    } else {
                        result.note(isPermanent: Self.isRefusal(code))
                    }
                default:
                    break
                }
            case .own:
                guard var own = record.own else { continue }
                if Self.take(answer, into: &own, at: date, decoder: decoder) { result.progressed = true }
                record.own = own
            case .member(let id):
                guard var transcript = record.transcripts[id] else { continue }
                if Self.take(answer, into: &transcript, at: date, decoder: decoder) { result.progressed = true }
                record.transcripts[id] = transcript
            case .compactProbe(let id):
                guard var transcript = record.transcripts[id], case .member? = answer else { continue }
                transcript.switchToCompact()
                if Self.take(answer, into: &transcript, at: date, decoder: decoder) { result.progressed = true }
                record.transcripts[id] = transcript
            }
        }
        self.record = record
        return result
    }

    private func take(
        _ board: HostSwarmScan.Board, isOlder: Bool, decoder: JSONDecoder, into record: inout AgySwarmRecord
    ) {
        let lines = board.lines.compactMap { AgySwarmRecord.Line($0.data, epoch: $0.epoch, decoder: decoder) }
        if isOlder {
            guard board.cursor.next == record.board.first else {
                record.board = AgySwarmRecord.Paged()
                record.apply(board: [], reach: .whole)
                return
            }
            record.board.first = board.first
            record.board.hasEarlier = board.first > 0
            record.apply(board: lines, reach: .older)
            return
        }
        if board.isWhole {
            record.board.first = board.first
            record.board.hasEarlier = board.first > 0
        }
        record.board.cursor = board.cursor
        record.board.isRead = true
        record.board.hasLater = board.cursor.next < board.size && !board.lines.isEmpty
        record.apply(board: lines, reach: board.isWhole ? .whole : .newer)
    }

    private func take(
        _ events: HostSwarmScan.Events, steps: [AgyStep], isOlder: Bool, into record: inout AgySwarmRecord
    ) {
        if isOlder {
            record.events.first = events.first
            record.events.hasEarlier = events.hasEarlier
            record.apply(events: steps, reach: .older)
            return
        }
        if events.isWhole {
            record.events.first = events.first
            record.events.hasEarlier = events.hasEarlier
        }
        record.events.cursor = events.cursor
        record.events.isRead = true
        record.apply(events: steps, reach: events.isWhole ? .whole : .newer)
    }

    private static func take(
        _ answer: HostSwarmScan.Answer?, into transcript: inout AgySwarmRecord.Transcript, at date: Date,
        decoder: JSONDecoder
    ) -> Bool {
        transcript.lastLookAt = date
        switch answer {
        case .member(let member)?:
            let wasUnread = transcript.needsReading
            transcript.apply(
                steps(member.rows, decoder: decoder).compactMap(AgySwarmDigestStep.init),
                reach: member.isWhole ? .whole : .newer, cursor: member.cursor)
            return wasUnread || transcript.needsReading
        case .refused(let code)?:
            guard code == HostSwarmScan.missingCode else {
                transcript.noteFailure(isPermanent: isRefusal(code))
                return false
            }
            let wasUnread = !transcript.isRead
            transcript.noteMissing()
            return wasUnread
        default:
            return false
        }
    }

    private static func steps(_ rows: [Data], decoder: JSONDecoder) -> [AgyStep] {
        rows.compactMap { AgyStep.decode(ChatLine(offset: 0, data: $0), using: decoder) }
    }

    private static func isRefusal(_ code: Int32) -> Bool {
        code == HostSwarmScan.deniedCode || code == HostSwarmScan.notPermittedCode
            || code == HostSwarmScan.tooLargeCode
    }

    private static func isRefusal(_ error: any Error) -> Bool {
        switch error {
        case TransportError.hostFileUnreadable(status: 3), Fault.tooLarge: true
        default: false
        }
    }

    // MARK: Tails over SFTP

    private mutating func tailAll(
        directory: String, files: ChatHostFiles, limits: Limits, now: @Sendable () -> Date,
        isCancellation: (any Error) -> Bool
    ) async throws -> Outcome {
        var result = Scanned()
        do {
            try await tailRoster(RemoteFilePath.join(directory, "members.json"), files: files, now: now)
        } catch {
            if isCancellation(error) { return .stopped }
            result.note(isPermanent: Self.isRefusal(error))
        }
        guard let record, record.hasRoster else { return .failed(isPermanent: result.trouble ?? false) }
        var feeds: [(feed: Feed, path: String)] = [(feed: .board, path: RemoteFilePath.join(directory, "board.jsonl"))]
        if let path = Self.fullTranscriptPath(in: record.root, conversationID: record.coordinatorID) {
            feeds.append((feed: .events, path: path))
        }
        for (feed, path) in feeds {
            do {
                try await tail(feed, path: path, files: files, limits: limits, now: now)
            } catch {
                if isCancellation(error) { return .stopped }
                result.note(isPermanent: Self.isRefusal(error))
            }
        }
        guard await tailMembers(files: files, limits: limits, now: now, isCancellation: isCancellation) else {
            return .stopped
        }
        return result.trouble.map { .failed(isPermanent: $0) } ?? .done
    }

    private mutating func tailRoster(_ path: String, files: ChatHostFiles, now: @Sendable () -> Date) async throws {
        guard let status = try await files.status(path), let size = status.size else { throw Fault.unreadable }
        if let rosterMark, let modified = rosterMark.modified, rosterMark.size == size,
            status.modificationTime == modified
        {
            return
        }
        guard size <= UInt64(HostSwarmScan.rosterLimit) else { throw Fault.tooLarge }
        guard let data = try await files.read(path: path, from: 0, to: size, chunk: Self.readChunk),
            let raw = AgySwarmParser.parseRoster(data)
        else { throw Fault.unreadable }
        record?.apply(roster: raw)
        let hostNow = Int64(now().addingTimeInterval(clockSkew).timeIntervalSince1970)
        let isSettled = status.modificationTime.map { Int64($0) + 2 <= hostNow } ?? false
        rosterMark = RosterMark(size: size, modified: isSettled ? status.modificationTime : nil, fingerprint: nil)
    }

    private mutating func tail(
        _ feed: Feed, path: String, files: ChatHostFiles, limits: Limits, now: @Sendable () -> Date
    ) async throws {
        guard var paged = feed == .board ? record?.board : record?.events else { return }
        repeat {
            let known = paged.cursor
            guard
                let piece = try await Self.newer(
                    path, cursor: known, tail: limits.firstPage, budget: limits.page, skipsAhead: false, files: files)
            else {
                guard known == nil else { throw Fault.unreadable }
                paged.isRead = true
                store(paged, of: feed, lines: [], reach: .newer)
                return
            }
            noteChange(from: known?.modified, to: piece.cursor.modified, at: now())
            if piece.isWhole {
                paged.first = piece.first
                paged.hasEarlier = piece.first > 0
            }
            paged.cursor = piece.cursor
            paged.isRead = true
            paged.hasLater = piece.hasLater
            store(paged, of: feed, lines: piece.lines, reach: piece.isWhole ? .whole : .newer)
        } while paged.hasLater
        var isInsideLine = false
        while paged.hasEarlier {
            guard
                let piece = try await Self.window(
                    path, end: paged.first, span: limits.page, modified: nil, files: files),
                piece.first < paged.first,
                isInsideLine || piece.lines.isEmpty || piece.cursor.next == paged.first
            else {
                store(AgySwarmRecord.Paged(), of: feed, lines: [], reach: .whole)
                throw Fault.unreadable
            }
            isInsideLine = piece.lines.isEmpty
            paged.first = piece.first
            paged.hasEarlier = piece.first > 0
            store(paged, of: feed, lines: piece.lines, reach: .older)
        }
    }

    private mutating func store(
        _ paged: AgySwarmRecord.Paged, of feed: Feed, lines: [ChatLine], reach: AgySwarmRecord.Reach
    ) {
        let decoder = JSONDecoder()
        switch feed {
        case .board:
            record?.board = paged
            record?.apply(
                board: lines.compactMap { AgySwarmRecord.Line($0.data, epoch: nil, decoder: decoder) }, reach: reach)
        case .events:
            record?.events = paged
            record?.apply(events: lines.compactMap { AgyStep.decode($0, using: decoder) }, reach: reach)
        }
    }

    private mutating func tailMembers(
        files: ChatHostFiles, limits: Limits, now: @Sendable () -> Date, isCancellation: (any Error) -> Bool
    ) async -> Bool {
        if var own = record?.own {
            do {
                _ = try await tail(&own, files: files, limits: limits, now: now)
            } catch {
                if isCancellation(error) { return false }
                own.noteFailure(isPermanent: Self.isRefusal(error))
            }
            record?.own = own
        }
        var tried: Set<String> = []
        while true {
            let due = dueMembers(limits: limits, at: now()).filter { !tried.contains($0.id) }
            guard !due.isEmpty else { return true }
            var budget = limits.tailBytes
            for followed in due.prefix(limits.tailMembers) where budget > 0 {
                tried.insert(followed.id)
                guard var transcript = record?.transcripts[followed.id] else { continue }
                do {
                    budget -= try await tail(&transcript, files: files, limits: limits, now: now)
                } catch {
                    if isCancellation(error) { return false }
                    transcript.noteFailure(isPermanent: Self.isRefusal(error))
                }
                record?.transcripts[followed.id] = transcript
                record?.forgetNudge(followed.member.name)
            }
            guard record?.isPresentable == false else { return true }
        }
    }

    private func dueMembers(limits: Limits, at date: Date) -> [AgySwarmRecord.Followed] {
        guard let record else { return [] }
        var ranked: [(rank: Int, seen: Date, followed: AgySwarmRecord.Followed)] = []
        for followed in record.followed() {
            guard let transcript = record.transcripts[followed.id] else { continue }
            let seen = transcript.lastLookAt ?? .distantPast
            let rank: Int
            if transcript.needsReading {
                rank = 0
            } else if transcript.digest.value.pausedSince == nil {
                rank = 1
            } else if record.nudged.contains(followed.member.name) || followed.member.isKilled {
                rank = 2
            } else if date.timeIntervalSince(seen) >= limits.waitingInterval {
                rank = 3
            } else {
                continue
            }
            ranked.append((rank: rank, seen: seen, followed: followed))
        }
        ranked.sort { $0.rank == $1.rank ? $0.seen < $1.seen : $0.rank < $1.rank }
        return ranked.map(\.followed)
    }

    private mutating func tail(
        _ transcript: inout AgySwarmRecord.Transcript, files: ChatHostFiles, limits: Limits,
        now: @Sendable () -> Date
    ) async throws -> Int {
        if transcript.usesFull, try await files.status(transcript.compactPath) != nil {
            transcript.switchToCompact()
        }
        var bytes = 0
        for _ in 0..<3 {
            let known = transcript.nextCursor
            let piece = try await Self.newer(
                transcript.path, cursor: known, tail: limits.memberTail, budget: limits.memberTail, skipsAhead: true,
                files: files)
            let date = now()
            transcript.lastLookAt = date
            guard let piece else {
                transcript.noteMissing()
                guard transcript.usesFull else { break }
                continue
            }
            noteChange(from: known?.modified, to: piece.cursor.modified, at: date)
            Self.take(piece, into: &transcript)
            bytes += piece.bytes
            let value = transcript.digest.value
            if piece.isWhole, piece.first > 0, !value.hasSteps || value.lastWorkAt == nil,
                let wide = try await Self.window(
                    transcript.path, end: piece.cursor.next, span: limits.wideMemberTail,
                    modified: piece.cursor.modified, files: files)
            {
                Self.take(wide, into: &transcript)
                bytes += wide.bytes
            }
            guard transcript.needsReading else { break }
        }
        return bytes
    }

    private static func take(_ piece: Piece, into transcript: inout AgySwarmRecord.Transcript) {
        let decoder = JSONDecoder()
        let steps = piece.lines.compactMap { AgyStep.decode($0, using: decoder) }
        transcript.apply(
            steps.compactMap(AgySwarmDigestStep.init), reach: piece.isWhole ? .whole : .newer, cursor: piece.cursor,
            startsMidway: piece.first > 0)
    }

    private mutating func noteChange(from previous: UInt32?, to modified: UInt32?, at date: Date) {
        guard let previous, let modified, modified > previous, let lastLookAt else { return }
        let instant = Date(timeIntervalSince1970: TimeInterval(modified))
        noteHostTime(from: instant.timeIntervalSince(date), to: instant.timeIntervalSince(lastLookAt) + 1)
    }

    private static func newer(
        _ path: String, cursor: AgySwarmRecord.Cursor?, tail: Int, budget: Int, skipsAhead: Bool, files: ChatHostFiles
    ) async throws -> Piece? {
        guard let status = try await files.status(path) else { return nil }
        guard let size = status.size else { throw Fault.unreadable }
        if let cursor, cursor.next <= size, !skipsAhead || size - cursor.next <= UInt64(budget) {
            let anchor = cursor.anchor ?? Data()
            if cursor.next == size, anchor.isEmpty || status.modificationTime == cursor.modified {
                return Piece(lines: [], first: cursor.next, cursor: cursor, isWhole: false, hasLater: false, bytes: 0)
            }
            let from = cursor.next - min(cursor.next, UInt64(anchor.count))
            var span = budget
            while true {
                let end = min(size, cursor.next + UInt64(span))
                guard let data = try await files.read(path: path, from: from, to: end, chunk: readChunk) else {
                    return nil
                }
                guard Data(data.prefix(anchor.count)) == anchor else { break }
                let framed = frame(Data(data.dropFirst(anchor.count)), at: cursor.next)
                let isInsideLine = framed.lines.isEmpty && end < size
                if isInsideLine, span < longestLine {
                    span *= 2
                    continue
                }
                let stop = isInsideLine ? end : framed.end
                let next = AgySwarmRecord.Cursor(
                    next: stop, modified: status.modificationTime, anchor: mark(before: stop, in: data, from: from))
                return Piece(
                    lines: framed.lines, first: cursor.next, cursor: next, isWhole: false, hasLater: end < size,
                    bytes: data.count)
            }
        }
        return try await window(path, end: size, span: tail, modified: status.modificationTime, files: files)
    }

    private static func window(
        _ path: String, end: UInt64, span: Int, modified: UInt32?, files: ChatHostFiles
    ) async throws -> Piece? {
        var span = span
        while true {
            let start = end > UInt64(span) ? end - UInt64(span) : 0
            let from = start > 0 ? start - 1 : 0
            guard let data = try await files.read(path: path, from: from, to: end, chunk: readChunk) else {
                return nil
            }
            var body = data
            var first = start
            if start > 0 {
                if let newline = data.firstIndex(of: 0x0A) {
                    let next = data.index(after: newline)
                    first = from + UInt64(data.distance(from: data.startIndex, to: next))
                    body = Data(data[next...])
                } else {
                    body = Data()
                }
            }
            let framed = frame(body, at: first)
            if framed.lines.isEmpty, start > 0, span < longestLine {
                span *= 2
                continue
            }
            let next = AgySwarmRecord.Cursor(
                next: framed.end, modified: modified, anchor: mark(before: framed.end, in: data, from: from))
            return Piece(
                lines: framed.lines, first: first, cursor: next, isWhole: true, hasLater: false, bytes: data.count)
        }
    }

    private static func frame(_ data: Data, at offset: UInt64) -> (lines: [ChatLine], end: UInt64) {
        var lines: [ChatLine] = []
        var cursor = data.startIndex
        while cursor < data.endIndex, let newline = data[cursor...].firstIndex(of: 0x0A) {
            if newline > cursor {
                let start = offset + UInt64(data.distance(from: data.startIndex, to: cursor))
                lines.append(ChatLine(offset: start, data: Data(data[cursor..<newline])))
            }
            cursor = data.index(after: newline)
        }
        return (lines: lines, end: offset + UInt64(data.distance(from: data.startIndex, to: cursor)))
    }

    private static func mark(before end: UInt64, in data: Data, from: UInt64) -> Data? {
        guard end > from else { return nil }
        let count = min(Int(end - from), data.count)
        return Data(data.prefix(count).suffix(HostSwarmScan.anchorLength))
    }

    // MARK: Paths

    package static func swarmDirectory(in root: String, coordinatorID: String) -> String? {
        guard let canonical = ConversationReference.canonicalUUID(coordinatorID) else { return nil }
        let directory = RemoteFilePath.join(
            AgyTranscriptLocator.folder(in: root, id: canonical), ".system_generated", "swarm")
        return RemoteFilePath.isAcceptable(directory) ? directory : nil
    }

    package static func compactTranscriptPath(in root: String, conversationID: String) -> String? {
        guard let canonical = ConversationReference.canonicalUUID(conversationID) else { return nil }
        let path = RemoteFilePath.join(
            AgyTranscriptLocator.folder(in: root, id: canonical), ".system_generated", "logs", "transcript.jsonl")
        return RemoteFilePath.isAcceptable(path) ? path : nil
    }

    package static func fullTranscriptPath(in root: String, conversationID: String) -> String? {
        guard let canonical = ConversationReference.canonicalUUID(conversationID) else { return nil }
        let path = AgyTranscriptLocator.transcriptPath(
            inFolder: AgyTranscriptLocator.folder(in: root, id: canonical))
        return RemoteFilePath.isAcceptable(path) ? path : nil
    }
}
