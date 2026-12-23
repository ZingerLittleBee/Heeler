import Foundation
import HeelerCore

struct AgySwarmRecord: Sendable {
    typealias Cursor = HostSwarmScan.Cursor

    enum Reach: Sendable {
        case whole
        case newer
        case older
    }

    struct Transcript: Sendable {
        private static let maximumFailures = 3

        let compactPath: String
        let fullPath: String?
        var usesFull = false
        var cursor: Cursor?
        var digest: AgySwarmDigest
        var isRead = false
        var isRefused = false
        var failures = 0
        var hasFinalRead = false
        var lastLookAt: Date?

        init?(root: String, conversationID: String, isCoordinator: Bool) {
            guard let path = AgySwarmFollower.compactTranscriptPath(in: root, conversationID: conversationID) else {
                return nil
            }
            compactPath = path
            fullPath = AgySwarmFollower.fullTranscriptPath(in: root, conversationID: conversationID)
            digest = AgySwarmDigest(isCoordinator: isCoordinator)
        }

        var path: String { usesFull ? fullPath ?? compactPath : compactPath }
        var needsReading: Bool { !isRead || digest.needsWholeRead }
        var nextCursor: Cursor? { digest.needsWholeRead ? nil : cursor }

        mutating func apply(
            _ steps: [AgySwarmDigestStep], reach: Reach, cursor: Cursor, startsMidway: Bool = false
        ) {
            if reach == .whole {
                digest.replace(with: steps, startsMidway: startsMidway)
            } else {
                digest.append(steps)
            }
            self.cursor = cursor
            isRead = true
            isRefused = false
            failures = 0
            digest.noteRead(modified: cursor.modified, isCaughtUp: !digest.needsWholeRead)
        }

        mutating func noteMissing() {
            if usesFull || fullPath == nil {
                usesFull = false
                isRead = true
                isRefused = false
                failures = 0
                digest.noteRead(modified: nil, isCaughtUp: true)
            } else {
                usesFull = true
            }
            cursor = nil
        }

        mutating func noteFailure(isPermanent: Bool) {
            failures += 1
            guard isPermanent || failures >= Self.maximumFailures else { return }
            isRefused = true
            digest.noteRead(modified: nil, isCaughtUp: false)
        }

        mutating func switchToCompact() {
            usesFull = false
            cursor = nil
        }
    }

    struct Paged: Sendable {
        var cursor: Cursor?
        var first: UInt64 = 0
        var hasEarlier = false
        var hasLater = false
        var isRead = false

        var isComplete: Bool { isRead && !hasEarlier && !hasLater }
    }

    struct Line: Sendable {
        var raw: AgySwarmParser.RawBoardLine
        var date: Date?

        init?(_ data: Data, epoch: Int64?, decoder: JSONDecoder) {
            guard let raw = AgySwarmParser.parseBoardLine(data, using: decoder) else { return nil }
            self.raw = raw
            date =
                epoch.map { Date(timeIntervalSince1970: TimeInterval($0)) }
                ?? AgySwarmParser.boardInstant(raw.time)
        }
    }

    struct Followed: Sendable {
        let member: AgySwarmEvidence.Member
        let id: String
    }

    private struct HostOffset {
        var clock: Int64
        var offset: Int64
    }

    private static let textBudget = 4 << 20
    static let cutText = 700
    private static let widestOffset: Int64 = 15 * 3_600

    let root: String
    let coordinatorID: String
    var board = Paged()
    var events = Paged()
    var transcripts: [String: Transcript] = [:]
    var own: Transcript?
    private(set) var hasRoster = false
    private(set) var members: [AgySwarmEvidence.Member] = []
    private(set) var structureRevision = 0
    private(set) var textBytes = 0
    private(set) var nudged: Set<String> = []
    private var names = AgySwarmParser.NameIndex([])
    private var posts: [AgySwarmEvidence.Post] = []
    private var clocks: [Int64?] = []
    private var controls: [AgySwarmParser.RawBoardLine] = []
    private var channels: [AgySwarmSnapshot.Channel] = []
    private var digest = AgySwarmDigestEvents()
    private var reported: Set<String> = []
    private var needsDates = false

    init(root: String, coordinatorID: String) {
        self.root = root
        self.coordinatorID = coordinatorID
        own = Transcript(root: root, conversationID: coordinatorID, isCoordinator: true)
    }

    var isTextHeavy: Bool { textBytes >= Self.textBudget }

    mutating func apply(roster: AgySwarmParser.RawRoster) {
        hasRoster = true
        let next = roster.members
            .map { name, raw in
                AgySwarmEvidence.Member(
                    name: name, conversationID: raw.conversationID,
                    role: AgySwarmParser.effectiveRole(name: name, storedRole: raw.role), model: raw.model,
                    workspaceMode: raw.workspaceMode, isKilled: raw.isKilled)
            }
            .sorted { lhs, rhs in
                lhs.isCoordinator == rhs.isCoordinator ? lhs.name < rhs.name : lhs.isCoordinator
            }
        guard next != members else { return }
        members = next
        names = AgySwarmParser.NameIndex(next.map(\.name))
        var kept: [String: Transcript] = [:]
        for member in next where !isAgent(member) {
            guard let id = ConversationReference.canonicalUUID(member.conversationID) else { continue }
            kept[id] = transcripts[id] ?? Transcript(root: root, conversationID: id, isCoordinator: false)
        }
        transcripts = kept
        needsDates = true
        noteReports()
        structureRevision &+= 1
    }

    private func isAgent(_ member: AgySwarmEvidence.Member) -> Bool {
        member.isCoordinator || ConversationReference.canonicalUUID(member.conversationID) == coordinatorID
    }

    mutating func apply(board lines: [Line], reach: Reach) {
        if reach == .whole {
            posts = []
            clocks = []
            controls = []
            textBytes = 0
        }
        guard !lines.isEmpty || reach == .whole else { return }
        var added: [AgySwarmEvidence.Post] = []
        var addedClocks: [Int64?] = []
        var addedControls: [AgySwarmParser.RawBoardLine] = []
        added.reserveCapacity(lines.count)
        for line in lines {
            let raw = line.raw
            guard raw.control == nil else {
                addedControls.append(raw)
                continue
            }
            added.append(
                AgySwarmEvidence.Post(
                    seq: raw.seq, author: raw.agent, text: raw.text, date: line.date, channel: raw.channel,
                    isBrief: raw.isBrief, tokens: raw.tokens))
            addedClocks.append(line.date == nil ? AgySwarmParser.boardClock(raw.time) : nil)
            textBytes += raw.text.utf8.count
            if line.date == nil { needsDates = true }
            if reach == .newer {
                for token in raw.tokens.mentionTokens { nudged.formUnion(names.names(for: token)) }
            }
        }
        if reach == .older {
            posts.insert(contentsOf: added, at: 0)
            clocks.insert(contentsOf: addedClocks, at: 0)
            controls.insert(contentsOf: addedControls, at: 0)
        } else {
            posts.append(contentsOf: added)
            clocks.append(contentsOf: addedClocks)
            controls.append(contentsOf: addedControls)
        }
        if !addedControls.isEmpty || reach == .whole {
            channels = AgySwarmParser.channelRegistry(from: controls)
        }
        cutOldText()
        noteReports()
        structureRevision &+= 1
    }

    private mutating func cutOldText() {
        guard isTextHeavy else { return }
        for index in posts.indices {
            guard isTextHeavy else { return }
            let bytes = posts[index].text.utf8.count
            guard bytes > Self.cutText else { continue }
            posts[index].text = Self.clipped(posts[index].text, to: Self.cutText)
            textBytes -= bytes - posts[index].text.utf8.count
        }
    }

    private static func clipped(_ text: String, to bytes: Int) -> String {
        var end = text.utf8.index(text.startIndex, offsetBy: bytes)
        while end > text.startIndex, String.Index(end, within: text) == nil {
            end = text.utf8.index(before: end)
        }
        return String(text[..<end]) + "…"
    }

    mutating func apply(events steps: [AgyStep], reach: Reach) {
        let before = digest.value
        let kills = digest.kills
        switch reach {
        case .whole:
            digest = AgySwarmDigestEvents()
            digest.append(steps)
        case .newer:
            digest.append(steps)
        case .older:
            digest.prepend(steps)
        }
        guard digest.value != before || digest.kills != kills else { return }
        needsDates = true
        structureRevision &+= 1
    }

    mutating func forgetNudge(_ name: String) {
        nudged.remove(name)
    }

    private mutating func noteReports() {
        var briefs: [String: Int] = [:]
        var reports: [String: Int] = [:]
        for post in posts {
            if post.isBrief {
                for token in post.tokens.leadingMentionTokens {
                    for name in names.names(for: token) { briefs[name] = post.seq }
                }
            } else if AgySwarmParser.hasLeadingTag("[done]", in: post.text) {
                reports[post.author] = post.seq
            }
        }
        reported = Set(reports.filter { $0.value > (briefs[$0.key] ?? 0) }.keys)
    }

    func followed() -> [Followed] {
        members.compactMap { member -> Followed? in
            guard !isAgent(member), let id = ConversationReference.canonicalUUID(member.conversationID),
                let transcript = transcripts[id]
            else { return nil }
            if member.isKilled, transcript.hasFinalRead || reported.contains(member.name) { return nil }
            return Followed(member: member, id: id)
        }
    }

    mutating func noteFinalReads(since start: Date) {
        for followed in self.followed() where followed.member.isKilled {
            guard let transcript = transcripts[followed.id], !transcript.needsReading,
                let lastLookAt = transcript.lastLookAt, lastLookAt >= start
            else { continue }
            transcripts[followed.id]?.hasFinalRead = true
        }
    }

    var isPresentable: Bool {
        guard hasRoster, board.isComplete, events.isComplete else { return false }
        if let own, !own.isRead, !own.isRefused { return false }
        return followed().allSatisfy { followed in
            guard let transcript = transcripts[followed.id] else { return true }
            return transcript.isRefused || !transcript.needsReading
        }
    }

    var isCaughtUp: Bool {
        guard hasRoster, board.isComplete, events.isComplete, own?.digest.value.isCaughtUp != false else { return false }
        return followed().allSatisfy { transcripts[$0.id]?.digest.value.isCaughtUp == true }
    }

    func membersAwaitingApproval() -> Set<String> {
        Set(
            members.compactMap { member -> String? in
                guard !member.isKilled, !isAgent(member),
                    let id = ConversationReference.canonicalUUID(member.conversationID),
                    transcripts[id]?.digest.waitsForApproval == true
                else { return nil }
                return member.name
            })
    }

    mutating func evidence(
        reading: AgySwarmEvidence.Reading, clockSkew: TimeInterval
    ) -> AgySwarmEvidence {
        resolveDates()
        var coordinator = digest.value
        coordinator.own = own?.digest.value ?? AgySwarmMemberDigest()
        coordinator.own.kills = digest.kills
        var digests: [String: AgySwarmMemberDigest] = [:]
        for member in members where !isAgent(member) {
            guard let id = ConversationReference.canonicalUUID(member.conversationID),
                let transcript = transcripts[id], transcript.isRead
            else { continue }
            digests[member.name] = transcript.digest.value
        }
        return AgySwarmEvidence(
            swarmID: coordinatorID, members: members, channels: channels, posts: posts,
            structureRevision: structureRevision, coordinator: coordinator, digests: digests, reading: reading,
            isCaughtUp: isCaughtUp, clockSkew: clockSkew, seenAt: seenAt?.addingTimeInterval(clockSkew))
    }

    private var seenAt: Date? {
        var looks: [Date] = []
        if let own, !own.isRefused, let lastLookAt = own.lastLookAt { looks.append(lastLookAt) }
        for followed in self.followed() {
            guard let transcript = transcripts[followed.id], !transcript.isRefused,
                transcript.digest.value.pausedSince == nil, let lastLookAt = transcript.lastLookAt
            else { continue }
            looks.append(lastLookAt)
        }
        return looks.min()
    }

    private mutating func resolveDates() {
        guard needsDates else { return }
        needsDates = false
        guard clocks.contains(where: { $0 != nil }) else { return }
        let offsets = hostOffsets()
        guard let first = offsets.first else { return }
        var next = 0
        var offset = first.offset
        for index in posts.indices {
            guard let clock = clocks[index] else { continue }
            while next < offsets.count, offsets[next].clock <= clock {
                offset = offsets[next].offset
                next += 1
            }
            let date = Date(timeIntervalSince1970: TimeInterval(clock - offset))
            if posts[index].date != date {
                posts[index].date = date
                structureRevision &+= 1
            }
        }
    }

    private func hostOffsets() -> [HostOffset] {
        var briefs: [String: Int64] = [:]
        for (index, post) in posts.enumerated() where post.isBrief {
            guard let clock = clocks[index], let token = post.tokens.leadingMentionTokens.first else { continue }
            for name in names.names(for: token) where briefs[name] == nil { briefs[name] = clock }
        }
        var offsets: [HostOffset] = []
        for addition in digest.value.additions {
            guard let date = addition.date, let clock = briefs[addition.member],
                let offset = Self.offset(clock: clock, instant: Int64(date.timeIntervalSince1970))
            else { continue }
            offsets.append(HostOffset(clock: clock, offset: offset))
        }
        if offsets.isEmpty, let modified = board.cursor?.modified, let clock = clocks.last ?? nil,
            let offset = Self.offset(clock: clock, instant: Int64(modified))
        {
            offsets.append(HostOffset(clock: clock, offset: offset))
        }
        return offsets.sorted { $0.clock < $1.clock }
    }

    private static func offset(clock: Int64, instant: Int64) -> Int64? {
        let quarters = (Double(clock - instant) / 900).rounded()
        let offset = Int64(quarters) * 900
        return abs(offset) <= widestOffset ? offset : nil
    }
}
