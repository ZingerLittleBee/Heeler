import Foundation
import HeelerExtensionCore

/// Live snapshot of an Antigravity CLI native Swarm (`brain/<id>/.system_generated/swarm`),
/// built read-only from `members.json`, `board.jsonl`, each member's compact
/// `transcript.jsonl`, and any `view.json` written by a narrator member.
package struct AgySwarmSnapshot: Equatable, Sendable {
    package enum MemberStatus: String, Equatable, Sendable {
        case working
        case waiting
        case error
        case killed

        package var isFinished: Bool { self == .killed }
    }

    package enum FailureKind: String, Equatable, Sendable {
        case quota
        case error
    }

    package struct Failure: Equatable, Sendable {
        package var kind: FailureKind
        package var detail: String

        package init(kind: FailureKind, detail: String) {
            self.kind = kind
            self.detail = detail
        }
    }

    package struct Member: Identifiable, Equatable, Sendable {
        package let name: String
        package let conversationID: String
        package var role: String
        package var model: String
        package var workspaceMode: String
        package var wakeMode: String
        package var status: MemberStatus
        package var isKilled: Bool
        package var isStuck: Bool
        package var steps: Int
        package var posts: Int
        package var unread: Int
        package var lastReadSeq: Int
        package var lastPostSeq: Int
        package var activity: String?
        package var failure: Failure?
        package var channels: [String]

        package var id: String { name }

        package var isCoordinator: Bool { role == "coordinator" || name == "coordinator" }

        /// Role observers (`narrator`, `monitor`, and `<name>-N` replacements)
        /// stay out of task-worker status counts and `Working` promotion.
        package var isRoleWorker: Bool {
            if isCoordinator { return false }
            if !role.isEmpty, role != "worker", role != "coordinator" {
                return true
            }
            return AgySwarmParser.isRoleWorkerName(name)
        }

        package var displayModel: String? {
            guard !model.isEmpty else { return nil }
            if let resolved = AgyModelCatalog.resolveModelSlug(model) {
                if let effort = resolved.effort {
                    return "\(resolved.model) · \(effort)"
                }
                return resolved.model
            }
            return model
        }

        package init(name: String, conversationID: String, role: String, model: String, workspaceMode: String, wakeMode: String, status: MemberStatus, isKilled: Bool, isStuck: Bool, steps: Int, posts: Int, unread: Int, lastReadSeq: Int, lastPostSeq: Int, activity: String? = nil, failure: Failure? = nil, channels: [String]) {
            self.name = name
            self.conversationID = conversationID
            self.role = role
            self.model = model
            self.workspaceMode = workspaceMode
            self.wakeMode = wakeMode
            self.status = status
            self.isKilled = isKilled
            self.isStuck = isStuck
            self.steps = steps
            self.posts = posts
            self.unread = unread
            self.lastReadSeq = lastReadSeq
            self.lastPostSeq = lastPostSeq
            self.activity = activity
            self.failure = failure
            self.channels = channels
        }
    }

    package struct Channel: Identifiable, Equatable, Sendable {
        package let name: String
        package var topic: String
        package var createdBy: String
        package var isArchived: Bool

        package var id: String { name }

        package init(name: String, topic: String, createdBy: String, isArchived: Bool) {
            self.name = name
            self.topic = topic
            self.createdBy = createdBy
            self.isArchived = isArchived
        }
    }

    package struct BoardMessage: Identifiable, Equatable, Sendable {
        package let seq: Int
        package let agent: String
        package let text: String
        package let time: String
        package let timestamp: Date?
        package let channel: String
        package let isBrief: Bool
        package let isControl: Bool
        package let mentions: [String]
        package let leadingMentions: [String]
        package let channelMentions: [String]
        package let mentionsAll: Bool
        package let isMarkedDone: Bool
        package let isMarkedStall: Bool
        package let shouldCollapseBrief: Bool
        package let lineCount: Int
        package let isLongPost: Bool
        package let displayTime: String?
        package let recipientSummary: String?
        package let rawCitedSeqs: [Int]

        package var id: Int { seq }

        package init(
            seq: Int,
            agent: String,
            text: String,
            time: String,
            timestamp: Date?,
            channel: String,
            isBrief: Bool,
            isControl: Bool,
            mentions: [String],
            leadingMentions: [String]? = nil,
            channelMentions: [String],
            mentionsAll: Bool,
            rawCitedSeqs: [Int]? = nil,
            shouldCollapseBrief: Bool? = nil,
            lineCount: Int? = nil,
            isLongPost: Bool? = nil,
            isMarkedDone: Bool? = nil,
            isMarkedStall: Bool? = nil,
            displayTime: String?? = nil
        ) {
            self.seq = seq
            self.agent = agent
            self.text = text
            self.time = time
            self.timestamp = timestamp
            self.channel = channel
            self.isBrief = isBrief
            self.isControl = isControl
            self.mentions = mentions
            let resolvedLeadingMentions = leadingMentions ?? mentions
            self.leadingMentions = resolvedLeadingMentions
            self.channelMentions = channelMentions
            self.mentionsAll = mentionsAll
            self.isMarkedDone = isMarkedDone ?? (!isBrief && !isControl && Self.hasLeadingTag("[done]", in: text))
            self.isMarkedStall = isMarkedStall ?? (!isBrief && !isControl && Self.hasLeadingTag("[stall]", in: text))
            self.shouldCollapseBrief =
                shouldCollapseBrief
                ?? (isBrief && Self.exceedsBriefPreviewLimits(text))
            let computedLines = lineCount ?? Self.countLines(in: text)
            self.lineCount = computedLines
            self.isLongPost = isLongPost ?? Self.exceedsCompactPreviewLimits(text, lineCount: computedLines)
            if let explicitTime = displayTime {
                self.displayTime = explicitTime
            } else {
                self.displayTime = Self.formatClockTime(time)
            }
            let summaryMentions = (isBrief && !resolvedLeadingMentions.isEmpty) ? resolvedLeadingMentions : mentions
            let summaryAll = (isBrief && !resolvedLeadingMentions.isEmpty) ? false : mentionsAll
            self.recipientSummary = Self.buildRecipientSummary(
                agent: agent, mentions: summaryMentions, channelMentions: channelMentions, mentionsAll: summaryAll)
            self.rawCitedSeqs =
                rawCitedSeqs
                ?? (isControl ? [] : AgySwarmParser.extractBoardTokens(in: text).citedSeqs)
        }

        package static func == (lhs: BoardMessage, rhs: BoardMessage) -> Bool {
            lhs.seq == rhs.seq
                && lhs.isControl == rhs.isControl
                && lhs.isBrief == rhs.isBrief
                && lhs.mentionsAll == rhs.mentionsAll
                && lhs.channel == rhs.channel
                && lhs.agent == rhs.agent
                && lhs.time == rhs.time
                && lhs.mentions == rhs.mentions
                && lhs.leadingMentions == rhs.leadingMentions
                && lhs.channelMentions == rhs.channelMentions
                && lhs.text == rhs.text
        }

        package var mentionsCoordinator: Bool {
            mentions.contains { $0.caseInsensitiveCompare("coordinator") == .orderedSame }
        }

        package func citedSeqs(in knownSeqs: Set<Int>) -> [Int] {
            guard !rawCitedSeqs.isEmpty else { return [] }
            var resolved: [Int] = []
            resolved.reserveCapacity(min(6, rawCitedSeqs.count))
            for n in rawCitedSeqs where n != seq && knownSeqs.contains(n) {
                resolved.append(n)
                if resolved.count == 6 { break }
            }
            return resolved
        }

        package static func hasLeadingTag(_ tag: String, in text: String) -> Bool {
            var rest = text.drop(while: \.isWhitespace)
            while rest.first == "@" {
                rest = rest.dropFirst().drop { !$0.isWhitespace }
                rest = rest.drop(while: \.isWhitespace)
            }
            return rest.prefix(tag.count).caseInsensitiveCompare(tag) == .orderedSame
        }

        package static func exceedsBriefPreviewLimits(_ text: String) -> Bool {
            if text.utf8.count > 1_440 || text.count > 360 { return true }
            var newlines = 0
            for byte in text.utf8 where byte == UInt8(ascii: "\n") {
                newlines += 1
                if newlines >= 6 { return true }
            }
            return false
        }

        /// Logical lines in a board post, ignoring trailing blank newlines.
        package static func countLines(in text: String) -> Int {
            let trimmed = text.trimmingCharacters(in: .newlines)
            guard !trimmed.isEmpty else { return 0 }
            var count = 1
            for byte in trimmed.utf8 where byte == UInt8(ascii: "\n") {
                count += 1
            }
            return count
        }

        /// Whether a post exceeds the 2-line compact directory preview and should
        /// advertise opening the dedicated Post Detail reader.
        package static func exceedsCompactPreviewLimits(_ text: String, lineCount: Int? = nil) -> Bool {
            let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { return false }
            let lines = lineCount ?? countLines(in: trimmed)
            if lines >= 3 { return true }
            if trimmed.utf8.count > 130 || trimmed.count > 100 { return true }
            if trimmed.contains("```") { return true }
            return false
        }

        package static func formatClockTime(_ time: String) -> String? {
            guard !time.isEmpty else { return nil }
            if let space = time.lastIndex(of: " ") {
                let clock = time[time.index(after: space)...]
                return String(clock.prefix(5))
            }
            return time
        }

        private static func buildRecipientSummary(
            agent: String, mentions: [String], channelMentions: [String], mentionsAll: Bool
        ) -> String? {
            var targets = mentions.filter { $0.caseInsensitiveCompare(agent) != .orderedSame }.map { "@\($0)" }
            targets.append(contentsOf: channelMentions.map { "@#\($0)" })
            if mentionsAll { targets.append("@all") }
            guard !targets.isEmpty else { return nil }
            return targets.joined(separator: " ")
        }

        package var singleLinePreview: String {
            text.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        }
    }

    package struct SystemAlert: Identifiable, Equatable, Sendable {
        package enum Kind: String, Equatable, Sendable {
            case quota
            case error
            case stuck
        }

        package let id: String
        package let kind: Kind
        package let member: String
        package let conversationID: String
        package let detail: String

        package init(id: String, kind: Kind, member: String, conversationID: String, detail: String) {
            self.id = id
            self.kind = kind
            self.member = member
            self.conversationID = conversationID
            self.detail = detail
        }
    }

    package struct NarratorOverview: Equatable, Sendable {
        package struct Phase: Equatable, Sendable {
            package var label: String
            package var index: Int
            package var total: Int

            package init(label: String, index: Int, total: Int) {
                self.label = label
                self.index = index
                self.total = total
            }
        }

        package struct AttentionItem: Identifiable, Equatable, Sendable {
            package let id: String
            package var kind: String
            package var severity: String
            package var title: String
            package var why: String

            package init(id: String, kind: String, severity: String, title: String, why: String) {
                self.id = id
                self.kind = kind
                self.severity = severity
                self.title = title
                self.why = why
            }
        }

        package struct Workstream: Identifiable, Equatable, Sendable {
            package let id: String
            package var title: String
            package var owners: [String]
            package var state: String
            package var note: String

            package init(id: String, title: String, owners: [String], state: String, note: String) {
                self.id = id
                self.title = title
                self.owners = owners
                self.state = state
                self.note = note
            }
        }

        package struct Milestone: Identifiable, Equatable, Sendable {
            package let id: String
            package var text: String

            package init(id: String, text: String) {
                self.id = id
                self.text = text
            }
        }

        package var headline: String
        package var phase: Phase?
        package var attention: [AttentionItem]
        package var workstreams: [Workstream]
        package var milestones: [Milestone]
        package var risks: [Milestone]
        package var asOfSeq: Int?

        package init(headline: String, phase: Phase? = nil, attention: [AttentionItem], workstreams: [Workstream], milestones: [Milestone], risks: [Milestone], asOfSeq: Int? = nil) {
            self.headline = headline
            self.phase = phase
            self.attention = attention
            self.workstreams = workstreams
            self.milestones = milestones
            self.risks = risks
            self.asOfSeq = asOfSeq
        }
    }

    package let id: String
    package var title: String
    package var head: Int
    package var members: [Member]
    package var messages: [BoardMessage] {
        didSet {
            rebuildBoardIndex()
        }
    }
    package private(set) var boardPosts: [BoardMessage]
    package private(set) var knownPostSeqs: Set<Int>
    package var boardRevision: Int
    package var channels: [Channel]
    package var systemAlerts: [SystemAlert]
    package var overview: NarratorOverview?
    package var isLive: Bool

    package init(
        id: String,
        title: String,
        head: Int,
        members: [Member],
        messages: [BoardMessage],
        boardPosts: [BoardMessage]? = nil,
        knownPostSeqs: Set<Int>? = nil,
        boardRevision: Int = 0,
        channels: [Channel],
        systemAlerts: [SystemAlert],
        overview: NarratorOverview?,
        isLive: Bool
    ) {
        self.id = id
        self.title = title
        self.head = head
        self.members = members
        self.messages = messages
        let posts = boardPosts ?? messages.filter { !$0.isControl }
        self.boardPosts = posts
        self.knownPostSeqs = knownPostSeqs ?? Set(posts.map(\.seq))
        self.boardRevision = boardRevision
        self.channels = channels
        self.systemAlerts = systemAlerts
        self.overview = overview
        self.isLive = isLive
    }

    private mutating func rebuildBoardIndex() {
        let posts = messages.filter { !$0.isControl }
        boardPosts = posts
        knownPostSeqs = Set(posts.map(\.seq))
        boardRevision &+= 1
    }

    package static func == (lhs: AgySwarmSnapshot, rhs: AgySwarmSnapshot) -> Bool {
        lhs.id == rhs.id
            && lhs.isLive == rhs.isLive
            && lhs.head == rhs.head
            && lhs.title == rhs.title
            && lhs.members == rhs.members
            && lhs.channels == rhs.channels
            && lhs.systemAlerts == rhs.systemAlerts
            && lhs.overview == rhs.overview
            && lhs.messages == rhs.messages
    }

    package var displayTitle: String {
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? String(localized: "Swarm") : trimmed
    }

    package var postCount: Int {
        boardPosts.count
    }

    package var taskWorkers: [Member] {
        members.filter { !$0.isCoordinator && !$0.isRoleWorker }
    }

    package var nonKilledMembers: [Member] {
        members.filter { !$0.isKilled }
    }

    package var killedMembers: [Member] {
        members.filter(\.isKilled)
    }

    package var activeTaskWorkers: [Member] {
        members.filter { $0.status == .working && !$0.isCoordinator && !$0.isRoleWorker }
    }

    package var waitingTaskWorkers: [Member] {
        members.filter { $0.status == .waiting && !$0.isCoordinator && !$0.isRoleWorker }
    }

    package var hasActiveWorkers: Bool {
        members.contains { $0.status == .working && !$0.isCoordinator && !$0.isRoleWorker }
    }

    package var hasSystemAlerts: Bool {
        !systemAlerts.isEmpty
    }

    package var holdsActivePace: Bool {
        isLive && members.contains { $0.status == .working && !$0.isStuck && !$0.isCoordinator && !$0.isRoleWorker }
    }

    package var latestPost: BoardMessage? {
        boardPosts.last
    }

    /// The brief assigning work to `memberName`, preferring briefs whose
    /// leading `@mention` addressees include `memberName` so an earlier brief
    /// for another worker that merely mentions `memberName` in its coordination
    /// prose does not hijack this worker's assignment.
    package func assignmentPost(for memberName: String) -> BoardMessage? {
        if let direct = boardPosts.first(where: { post in
            post.isBrief
                && post.leadingMentions.contains { $0.caseInsensitiveCompare(memberName) == .orderedSame }
        }) {
            return direct
        }
        return boardPosts.first { post in
            post.isBrief
                && post.leadingMentions.isEmpty
                && post.mentions.contains { $0.caseInsensitiveCompare(memberName) == .orderedSame }
        }
    }

    /// Single-line live ticker shown on the second row of `ChatSwarmLiveBar`.
    package var tickerText: String? {
        if let alert = systemAlerts.first {
            switch alert.kind {
            case .quota:
                return String(localized: "@\(alert.member) hit model limit · \(alert.detail)")
            case .error:
                return String(localized: "@\(alert.member) step failed · \(alert.detail)")
            case .stuck:
                return String(localized: "@\(alert.member) has shown no recent progress")
            }
        }
        let latest = latestPost
        if (latest == nil || latest?.isBrief == true),
            let active = activeTaskWorkers.first(where: { !($0.activity ?? "").isEmpty }),
            let activity = active.activity
        {
            return "@\(active.name) · \(activity)"
        }
        if let latest {
            let body = Self.stripLeadingMentions(latest.singleLinePreview)
            if let to = latest.recipientSummary {
                return "#\(latest.seq) \(latest.agent) → \(to): \(body)"
            }
            return "#\(latest.seq) \(latest.agent): \(body)"
        }
        if let active = activeTaskWorkers.first, let activity = active.activity, !activity.isEmpty {
            return "@\(active.name) · \(activity)"
        }
        return nil
    }

    private static func stripLeadingMentions(_ text: String) -> String {
        var words = text.split(separator: " ")[...]
        while let first = words.first, first.hasPrefix("@"), first.count > 1 {
            words.removeFirst()
        }
        let cleaned = words.joined(separator: " ")
        return cleaned.isEmpty ? text : cleaned
    }
}

// MARK: - Parsers & Rules

package enum AgySwarmParser {
    package static let mainChannel = "main"
    package static let viewMaxBytes = 64 * 1_024
    package static let stuckInterval: TimeInterval = 10 * 60
    package static let stepErrorSettleInterval: TimeInterval = 60

    package struct RawMember: Sendable {
        package var conversationID: String
        package var role: String
        package var model: String
        package var workspaceMode: String
        package var wakeMode: String
        package var waitSince: Int
        package var lastReadSeq: Int
        package var isKilled: Bool
        package var channels: [String]?

        package init(conversationID: String, role: String, model: String, workspaceMode: String, wakeMode: String, waitSince: Int, lastReadSeq: Int, isKilled: Bool, channels: [String]? = nil) {
            self.conversationID = conversationID
            self.role = role
            self.model = model
            self.workspaceMode = workspaceMode
            self.wakeMode = wakeMode
            self.waitSince = waitSince
            self.lastReadSeq = lastReadSeq
            self.isKilled = isKilled
            self.channels = channels
        }
    }

    package struct RawRoster: Sendable {
        package var title: String
        package var members: [String: RawMember]

        package init(title: String, members: [String: RawMember]) {
            self.title = title
            self.members = members
        }
    }

    package struct RawControl: Equatable, Sendable {
        package var op: String
        package var channel: String
        package var topic: String
        package var members: [String]

        package init(op: String, channel: String, topic: String, members: [String]) {
            self.op = op
            self.channel = channel
            self.topic = topic
            self.members = members
        }
    }

    package struct ExtractedBoardTokens: Equatable, Sendable {
        package var mentionTokens: [String] = []
        package var leadingMentionTokens: [String] = []
        package var channelMentions: [String] = []
        package var citedSeqs: [Int] = []

        package init(mentionTokens: [String] = [], leadingMentionTokens: [String] = [], channelMentions: [String] = [], citedSeqs: [Int] = []) {
            self.mentionTokens = mentionTokens
            self.leadingMentionTokens = leadingMentionTokens
            self.channelMentions = channelMentions
            self.citedSeqs = citedSeqs
        }
    }

    package struct RawBoardLine: Equatable, Sendable {
        package var seq: Int
        package var agent: String
        package var text: String
        package var time: String
        package var kind: String?
        package var channel: String
        package var control: RawControl?
        package var tokens: ExtractedBoardTokens
        package var parsedTimestamp: Date?
        package var isMarkedDone: Bool
        package var isMarkedStall: Bool
        package var shouldCollapseBrief: Bool
        package var lineCount: Int
        package var isLongPost: Bool
        package var displayTime: String?

        package init(
            seq: Int,
            agent: String,
            text: String,
            time: String,
            kind: String?,
            channel: String,
            control: RawControl?
        ) {
            self.seq = seq
            self.agent = agent
            self.text = text
            self.time = time
            self.kind = kind
            self.channel = channel
            self.control = control
            let isControl = control != nil
            let isBrief = kind == "brief"
            self.tokens = isControl ? ExtractedBoardTokens() : AgySwarmParser.extractBoardTokens(in: text)
            self.parsedTimestamp = AgySwarmParser.parseBoardTimestamp(time)
            self.isMarkedDone = !isControl && !isBrief && AgySwarmSnapshot.BoardMessage.hasLeadingTag("[done]", in: text)
            self.isMarkedStall = !isControl && !isBrief && AgySwarmSnapshot.BoardMessage.hasLeadingTag("[stall]", in: text)
            self.shouldCollapseBrief = isBrief && AgySwarmSnapshot.BoardMessage.exceedsBriefPreviewLimits(text)
            let computedLines = isControl ? 0 : AgySwarmSnapshot.BoardMessage.countLines(in: text)
            self.lineCount = computedLines
            self.isLongPost = !isControl && AgySwarmSnapshot.BoardMessage.exceedsCompactPreviewLimits(text, lineCount: computedLines)
            self.displayTime = AgySwarmSnapshot.BoardMessage.formatClockTime(time)
        }
    }

    private static func matchedRoleWorkerBase(_ name: String) -> String? {
        let bytes = name.utf8
        let base: String
        let rest: String.UTF8View.SubSequence
        if bytes.starts(with: "narrator".utf8) {
            base = "narrator"
            rest = bytes.dropFirst(8)
        } else if bytes.starts(with: "monitor".utf8) {
            base = "monitor"
            rest = bytes.dropFirst(7)
        } else {
            return nil
        }
        guard let first = rest.first else { return base }
        guard first == 0x2D else { return nil }
        let digits = rest.dropFirst()
        guard !digits.isEmpty, digits.allSatisfy({ $0 >= 0x30 && $0 <= 0x39 }) else { return nil }
        return base
    }

    package static func isRoleWorkerName(_ name: String) -> Bool {
        matchedRoleWorkerBase(name) != nil
    }

    package static func effectiveRole(name: String, storedRole: String) -> String {
        if !storedRole.isEmpty, storedRole != "worker" {
            return storedRole
        }
        if let matched = matchedRoleWorkerBase(name) {
            return matched
        }
        return storedRole.isEmpty ? "worker" : storedRole
    }

    package static func parseRoster(_ data: Data) -> RawRoster? {
        guard let root = try? JSONDecoder().decode(JSONValue.self, from: data),
            case .object(let top) = root
        else { return nil }
        let title = top["title"]?.stringValue ?? ""
        var members: [String: RawMember] = [:]
        if case .object(let rawMembers)? = top["members"] {
            for (name, value) in rawMembers {
                guard case .object(let fields) = value else { continue }
                let conv = fields["conversation_id"]?.stringValue ?? ""
                let role = fields["role"]?.stringValue ?? ""
                let model =
                    fields["model"]?.stringValue
                    ?? fields["applied_model"]?.stringValue
                    ?? fields["desired_model"]?.stringValue
                    ?? ""
                let ws = fields["workspace_mode"]?.stringValue ?? "inherit"
                let wake = fields["wake_mode"]?.stringValue ?? ""
                let waitSince = intValue(fields["wait_since"]) ?? 0
                let lastRead = intValue(fields["last_read_seq"]) ?? 0
                let killed =
                    fields["killed"] == .bool(true)
                    || fields["desired_state"]?.stringValue == "KILLED"
                    || fields["phase"]?.stringValue == "KILLED"
                var chans: [String]?
                if case .array(let items)? = fields["channels"] {
                    chans = items.compactMap(\.stringValue)
                }
                members[name] = RawMember(
                    conversationID: conv, role: role, model: model, workspaceMode: ws, wakeMode: wake,
                    waitSince: waitSince, lastReadSeq: lastRead, isKilled: killed, channels: chans)
            }
        }
        return RawRoster(title: title, members: members)
    }

    package static func parseBoardLine(_ line: ChatLine) -> RawBoardLine? {
        guard !line.isTruncated,
            let json = try? JSONDecoder().decode(JSONValue.self, from: line.data),
            case .object(let fields) = json
        else { return nil }
        let seq = intValue(fields["seq"]) ?? 0
        let agent = fields["agent"]?.stringValue ?? ""
        let text = fields["text"]?.stringValue ?? ""
        let time = fields["time"]?.stringValue ?? ""
        let kind = fields["kind"]?.stringValue
        let rawChannel = fields["channel"]?.stringValue ?? ""
        let channel = rawChannel.isEmpty ? mainChannel : rawChannel
        var control: RawControl?
        if case .object(let ctrl)? = fields["control"] {
            let op = ctrl["op"]?.stringValue ?? ""
            let ctrlChannel = ctrl["channel"]?.stringValue ?? ""
            let topic = ctrl["topic"]?.stringValue ?? ""
            let ctrlMembers: [String]
            if case .array(let arr)? = ctrl["members"] {
                ctrlMembers = arr.compactMap(\.stringValue)
            } else {
                ctrlMembers = []
            }
            control = RawControl(op: op, channel: ctrlChannel, topic: topic, members: ctrlMembers)
        }
        return RawBoardLine(
            seq: seq, agent: agent, text: text, time: time, kind: kind, channel: channel, control: control)
    }

    package static func parseOverview(_ data: Data) -> AgySwarmSnapshot.NarratorOverview? {
        guard data.count <= viewMaxBytes,
            let root = try? JSONDecoder().decode(JSONValue.self, from: data),
            case .object(let fields) = root
        else { return nil }
        let headline = String((fields["headline"]?.stringValue ?? "").prefix(400))
        var phase: AgySwarmSnapshot.NarratorOverview.Phase?
        if case .object(let phaseObj)? = fields["phase"],
            let index = intValue(phaseObj["index"]),
            let total = intValue(phaseObj["total"]),
            total > 0
        {
            let label = String((phaseObj["label"]?.stringValue ?? "").prefix(120))
            phase = .init(label: label, index: max(0, min(index, total)), total: total)
        }

        var attention: [AgySwarmSnapshot.NarratorOverview.AttentionItem] = []
        if case .array(let items)? = fields["attention"] {
            for (idx, item) in items.prefix(16).enumerated() {
                guard case .object(let obj) = item else { continue }
                let title = (obj["title"]?.stringValue ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                guard !title.isEmpty else { continue }
                let id = obj["id"]?.stringValue ?? "att-\(idx)"
                let kind = obj["kind"]?.stringValue ?? "fyi"
                let severity = obj["severity"]?.stringValue ?? "med"
                let why = obj["why"]?.stringValue ?? ""
                attention.append(
                    .init(
                        id: id, kind: kind, severity: severity,
                        title: String(title.prefix(200)), why: String(why.prefix(400))))
            }
        }

        var workstreams: [AgySwarmSnapshot.NarratorOverview.Workstream] = []
        if case .array(let items)? = fields["workstreams"] {
            for (idx, item) in items.prefix(24).enumerated() {
                guard case .object(let obj) = item else { continue }
                let title = (obj["title"]?.stringValue ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                guard !title.isEmpty else { continue }
                let id = obj["id"]?.stringValue ?? "ws-\(idx)"
                let state = obj["state"]?.stringValue ?? "active"
                let note = obj["note"]?.stringValue ?? ""
                let owners: [String]
                if case .array(let rawOwners)? = obj["owners"] {
                    owners = rawOwners.compactMap(\.stringValue)
                } else {
                    owners = []
                }
                workstreams.append(
                    .init(
                        id: id, title: String(title.prefix(200)), owners: owners, state: state,
                        note: String(note.prefix(320))))
            }
        }

        func parseMilestones(_ key: String, prefix: String) -> [AgySwarmSnapshot.NarratorOverview.Milestone] {
            guard case .array(let items)? = fields[key] else { return [] }
            return items.prefix(16).enumerated().compactMap { idx, item in
                guard case .object(let obj) = item else { return nil }
                let text = (obj["text"]?.stringValue ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                guard !text.isEmpty else { return nil }
                let id = obj["id"]?.stringValue ?? "\(prefix)-\(idx)"
                return .init(id: id, text: String(text.prefix(260)))
            }
        }

        let milestones = parseMilestones("milestones", prefix: "ms")
        let risks = parseMilestones("risks", prefix: "rk")
        let asOfSeq = intValue(fields["as_of_seq"])

        guard !headline.isEmpty || phase != nil || !attention.isEmpty || !workstreams.isEmpty
            || !milestones.isEmpty || !risks.isEmpty
        else { return nil }

        return AgySwarmSnapshot.NarratorOverview(
            headline: headline, phase: phase, attention: attention, workstreams: workstreams,
            milestones: milestones, risks: risks, asOfSeq: asOfSeq)
    }

    // MARK: Mentions & Channels

    package struct CompiledBoardHistory: Sendable {
        package var channels: [AgySwarmSnapshot.Channel]
        package var activeChannelNames: Set<String>
        package var messages: [AgySwarmSnapshot.BoardMessage]
        package var boardPosts: [AgySwarmSnapshot.BoardMessage]
        package var knownPostSeqs: Set<Int>
        package var postCounts: [String: (posts: Int, lastSeq: Int)]
        package var postsAreMonotonic: Bool

        package init(channels: [AgySwarmSnapshot.Channel], activeChannelNames: Set<String>, messages: [AgySwarmSnapshot.BoardMessage], boardPosts: [AgySwarmSnapshot.BoardMessage], knownPostSeqs: Set<Int>, postCounts: [String: (posts: Int, lastSeq: Int)], postsAreMonotonic: Bool) {
            self.channels = channels
            self.activeChannelNames = activeChannelNames
            self.messages = messages
            self.boardPosts = boardPosts
            self.knownPostSeqs = knownPostSeqs
            self.postCounts = postCounts
            self.postsAreMonotonic = postsAreMonotonic
        }
    }

    package static func extractBoardTokens(in text: String) -> ExtractedBoardTokens {
        guard text.utf8.contains(UInt8(ascii: "@")) || text.utf8.contains(UInt8(ascii: "#")) else {
            return ExtractedBoardTokens()
        }
        let reservedChannels: Set<String> = ["main", "all", "here"]
        var result = ExtractedBoardTokens()
        var seenMentions: Set<String> = []
        var seenLeadingMentions: Set<String> = []

        var leadCursor = text.startIndex
        while leadCursor < text.endIndex {
            while leadCursor < text.endIndex, text[leadCursor].isWhitespace {
                leadCursor = text.index(after: leadCursor)
            }
            guard leadCursor < text.endIndex, text[leadCursor] == "@" else { break }
            let afterAt = text.index(after: leadCursor)
            guard afterAt < text.endIndex, text[afterAt] != "#" else { break }
            var nameEnd = afterAt
            while nameEnd < text.endIndex, isNameCharacter(text[nameEnd]) {
                nameEnd = text.index(after: nameEnd)
            }
            guard nameEnd > afterAt else { break }
            var nextCursor = nameEnd
            if nextCursor < text.endIndex, text[nextCursor] == ":" || text[nextCursor] == "," {
                nextCursor = text.index(after: nextCursor)
            }
            guard nextCursor == text.endIndex || text[nextCursor].isWhitespace else { break }
            let token = text[afterAt..<nameEnd].lowercased()
            if seenLeadingMentions.insert(token).inserted {
                result.leadingMentionTokens.append(token)
            }
            leadCursor = nextCursor
        }

        var cursor = text.startIndex
        while let sigil = text[cursor...].firstIndex(where: { $0 == "@" || $0 == "#" }) {
            let ch = text[sigil]
            if ch == "@" {
                let validStart =
                    sigil == text.startIndex || !isNameCharacter(text[text.index(before: sigil)])
                let afterAt = text.index(after: sigil)
                if validStart, afterAt < text.endIndex {
                    if text[afterAt] == "#" {
                        let chanStart = text.index(after: afterAt)
                        var chanEnd = chanStart
                        var count = 0
                        while chanEnd < text.endIndex, count <= 24, isChannelTokenCharacter(text[chanEnd]) {
                            chanEnd = text.index(after: chanEnd)
                            count += 1
                        }
                        if count >= 1, count <= 24,
                            let first = text[chanStart].asciiValue,
                            (UInt8(ascii: "a")...UInt8(ascii: "z")).contains(first | 0x20),
                            chanEnd == text.endIndex || !isNameCharacter(text[chanEnd])
                        {
                            let lower = text[chanStart..<chanEnd].lowercased()
                            if !reservedChannels.contains(lower), !result.channelMentions.contains(lower) {
                                result.channelMentions.append(lower)
                            }
                        }
                        cursor = chanEnd
                        continue
                    } else {
                        var nameEnd = afterAt
                        while nameEnd < text.endIndex, isNameCharacter(text[nameEnd]) {
                            nameEnd = text.index(after: nameEnd)
                        }
                        if nameEnd > afterAt {
                            let token = text[afterAt..<nameEnd].lowercased()
                            if seenMentions.insert(token).inserted {
                                result.mentionTokens.append(token)
                            }
                            cursor = nameEnd
                            continue
                        }
                    }
                }
                cursor = afterAt
            } else {
                let validStart =
                    sigil == text.startIndex || !isCitationPrefixCharacter(text[text.index(before: sigil)])
                let afterHash = text.index(after: sigil)
                if validStart, afterHash < text.endIndex {
                    var digitEnd = afterHash
                    var digitCount = 0
                    while digitEnd < text.endIndex, text[digitEnd].isNumber {
                        digitEnd = text.index(after: digitEnd)
                        digitCount += 1
                    }
                    if digitCount >= 1, digitCount <= 5,
                        let seq = Int(text[afterHash..<digitEnd]),
                        !result.citedSeqs.contains(seq)
                    {
                        result.citedSeqs.append(seq)
                    }
                    if digitEnd > afterHash {
                        cursor = digitEnd
                        continue
                    }
                }
                cursor = afterHash
            }
        }
        return result
    }

    package static func resolveMentions(
        from extracted: [String], in rawText: String, rosterNames: [String]
    ) -> (mentions: [String], all: Bool) {
        guard !extracted.isEmpty else { return ([], false) }
        var exactByLower: [String: String] = [:]
        var shardedByPrefix: [String: [String]] = [:]
        var fallbackNames: [String] = []
        exactByLower.reserveCapacity(rosterNames.count)

        for name in rosterNames {
            let lowerName = name.lowercased()
            if lowerName.allSatisfy(isNameCharacter) {
                if exactByLower[lowerName] == nil {
                    exactByLower[lowerName] = name
                }
                if let dash = lowerName.lastIndex(of: "-") {
                    let suffix = lowerName[lowerName.index(after: dash)...]
                    if !suffix.isEmpty, suffix.allSatisfy({ $0.isASCII && $0.isNumber }) {
                        let prefix = String(lowerName[..<dash])
                        if !prefix.isEmpty {
                            shardedByPrefix[prefix, default: []].append(name)
                        }
                    }
                }
            } else {
                fallbackNames.append(name)
            }
        }

        var matched: [String] = []
        var seen: Set<String> = []
        var mentionsAll = false
        for token in extracted {
            if token == "all" {
                mentionsAll = true
            }
            if let exact = exactByLower[token], seen.insert(exact).inserted {
                matched.append(exact)
            }
            if let group = shardedByPrefix[token] {
                for member in group where seen.insert(member).inserted {
                    matched.append(member)
                }
            }
        }

        if !fallbackNames.isEmpty, !rawText.isEmpty {
            let lower = rawText.lowercased()
            for name in fallbackNames where !seen.contains(name) {
                if matchesNamedToken(in: lower, token: name.lowercased()) {
                    seen.insert(name)
                    matched.append(name)
                }
            }
        }

        return (matched, mentionsAll)
    }

    package static func mentions(in text: String, rosterNames: [String]) -> (mentions: [String], all: Bool) {
        let extracted = extractBoardTokens(in: text).mentionTokens
        return resolveMentions(from: extracted, in: text, rosterNames: rosterNames)
    }

    package static func channelMentions(in text: String) -> [String] {
        extractBoardTokens(in: text).channelMentions
    }

    private static func matchesNamedToken(in lowerText: String, token: String) -> Bool {
        guard !token.isEmpty else { return false }
        var searchStart = lowerText.startIndex
        while let atRange = lowerText[searchStart...].range(of: "@") {
            let atIndex = atRange.lowerBound
            defer { searchStart = lowerText.index(after: atIndex) }
            if atIndex > lowerText.startIndex {
                let prev = lowerText[lowerText.index(before: atIndex)]
                if isNameCharacter(prev) { continue }
            }
            let afterAt = lowerText.index(after: atIndex)
            guard lowerText[afterAt...].hasPrefix(token) else { continue }
            let end = lowerText.index(afterAt, offsetBy: token.count)
            if end == lowerText.endIndex || !isNameCharacter(lowerText[end]) {
                return true
            }
        }
        return false
    }

    private static func isNameCharacter(_ ch: Character) -> Bool {
        ch.isLetter || ch.isNumber || ch == "_" || ch == "-"
    }

    private static func isChannelTokenCharacter(_ ch: Character) -> Bool {
        guard let ascii = ch.asciiValue else { return false }
        let lower = ascii | 0x20
        return (lower >= UInt8(ascii: "a") && lower <= UInt8(ascii: "z"))
            || (ascii >= UInt8(ascii: "0") && ascii <= UInt8(ascii: "9"))
            || ascii == UInt8(ascii: "-")
    }

    private static func isCitationPrefixCharacter(_ ch: Character) -> Bool {
        ch.isLetter || ch.isNumber || ch == "_"
    }

    package static func channelRegistry(from rawLines: [RawBoardLine]) -> [AgySwarmSnapshot.Channel] {
        var order: [String] = []
        var byName: [String: AgySwarmSnapshot.Channel] = [:]
        for line in rawLines {
            guard let ctrl = line.control, !ctrl.channel.isEmpty, ctrl.channel != mainChannel else { continue }
            if ctrl.op == "create", byName[ctrl.channel] == nil {
                order.append(ctrl.channel)
                byName[ctrl.channel] = AgySwarmSnapshot.Channel(
                    name: ctrl.channel, topic: ctrl.topic, createdBy: line.agent, isArchived: false)
            } else if ctrl.op == "archive" {
                if byName[ctrl.channel] == nil {
                    order.append(ctrl.channel)
                    byName[ctrl.channel] = AgySwarmSnapshot.Channel(
                        name: ctrl.channel, topic: "", createdBy: "", isArchived: true)
                } else {
                    byName[ctrl.channel]?.isArchived = true
                }
            }
        }
        return order.compactMap { byName[$0] }
    }

    package static func buildBoardMessage(
        from raw: RawBoardLine,
        at index: Int,
        rosterNames: [String],
        activeChannelNames: Set<String>,
        postCounts: inout [String: (posts: Int, lastSeq: Int)]
    ) -> AgySwarmSnapshot.BoardMessage {
        let seq = raw.seq > 0 ? raw.seq : (index + 1)
        if raw.control != nil {
            return AgySwarmSnapshot.BoardMessage(
                seq: seq, agent: raw.agent, text: raw.text, time: raw.time, timestamp: raw.parsedTimestamp,
                channel: raw.channel, isBrief: false, isControl: true, mentions: [], leadingMentions: [],
                channelMentions: [], mentionsAll: false, rawCitedSeqs: [],
                shouldCollapseBrief: false, lineCount: 0, isLongPost: false,
                isMarkedDone: false, isMarkedStall: false,
                displayTime: raw.displayTime)
        }
        let parsedMentions = resolveMentions(
            from: raw.tokens.mentionTokens, in: raw.text, rosterNames: rosterNames)
        let parsedLeading = resolveMentions(
            from: raw.tokens.leadingMentionTokens, in: "", rosterNames: rosterNames)
        let chanMentions = raw.tokens.channelMentions.filter { activeChannelNames.contains($0) }
        var current = postCounts[raw.agent] ?? (posts: 0, lastSeq: 0)
        current.posts += 1
        current.lastSeq = seq
        postCounts[raw.agent] = current
        return AgySwarmSnapshot.BoardMessage(
            seq: seq, agent: raw.agent, text: raw.text, time: raw.time, timestamp: raw.parsedTimestamp,
            channel: raw.channel, isBrief: raw.kind == "brief", isControl: false,
            mentions: parsedMentions.mentions, leadingMentions: parsedLeading.mentions,
            channelMentions: chanMentions,
            mentionsAll: parsedMentions.all, rawCitedSeqs: raw.tokens.citedSeqs,
            shouldCollapseBrief: raw.shouldCollapseBrief, lineCount: raw.lineCount,
            isLongPost: raw.isLongPost, isMarkedDone: raw.isMarkedDone,
            isMarkedStall: raw.isMarkedStall, displayTime: raw.displayTime)
    }

    package static func compileBoardHistory(
        rawLines: [RawBoardLine], rosterNames: [String]
    ) -> CompiledBoardHistory {
        let channels = channelRegistry(from: rawLines)
        let activeChannelNames = Set(channels.filter { !$0.isArchived }.map(\.name))
        var postCounts: [String: (posts: Int, lastSeq: Int)] = [:]
        var messages: [AgySwarmSnapshot.BoardMessage] = []
        var boardPosts: [AgySwarmSnapshot.BoardMessage] = []
        var knownPostSeqs: Set<Int> = []
        messages.reserveCapacity(rawLines.count)
        boardPosts.reserveCapacity(rawLines.count)
        knownPostSeqs.reserveCapacity(rawLines.count)
        var postsAreMonotonic = true
        var lastPostSeq = Int.min

        for (idx, raw) in rawLines.enumerated() {
            let msg = buildBoardMessage(
                from: raw, at: idx, rosterNames: rosterNames, activeChannelNames: activeChannelNames,
                postCounts: &postCounts)
            messages.append(msg)
            if !msg.isControl {
                if msg.seq <= lastPostSeq {
                    postsAreMonotonic = false
                }
                lastPostSeq = msg.seq
                boardPosts.append(msg)
                knownPostSeqs.insert(msg.seq)
            }
        }
        return CompiledBoardHistory(
            channels: channels, activeChannelNames: activeChannelNames, messages: messages,
            boardPosts: boardPosts, knownPostSeqs: knownPostSeqs, postCounts: postCounts,
            postsAreMonotonic: postsAreMonotonic)
    }

    package static func unreadPostCount(
        for name: String, lastReadSeq: Int, in history: CompiledBoardHistory
    ) -> Int {
        let posts = history.boardPosts
        guard !posts.isEmpty else { return 0 }
        if history.postsAreMonotonic {
            var low = 0
            var high = posts.count
            while low < high {
                let mid = (low + high) / 2
                if posts[mid].seq > lastReadSeq {
                    high = mid
                } else {
                    low = mid + 1
                }
            }
            guard low < posts.count else { return 0 }
            var unread = 0
            for idx in low..<posts.count where posts[idx].agent != name {
                unread += 1
            }
            return unread
        }
        return posts.count { $0.seq > lastReadSeq && $0.agent != name }
    }

    package static func buildSnapshot(
        id: String,
        roster: RawRoster,
        rawLines: [RawBoardLine],
        transcripts: [String: AgySwarmMemberTranscript],
        overview: AgySwarmSnapshot.NarratorOverview?,
        isLive: Bool,
        now: Date
    ) -> AgySwarmSnapshot {
        let names = roster.members.keys.sorted()
        let compiled = compileBoardHistory(rawLines: rawLines, rosterNames: names)
        return buildSnapshot(
            id: id, roster: roster, sortedNames: names, compiledBoard: compiled, boardRevision: 0,
            transcripts: transcripts, overview: overview, isLive: isLive, now: now)
    }

    package static func buildSnapshot(
        id: String,
        roster: RawRoster,
        sortedNames names: [String],
        compiledBoard: CompiledBoardHistory,
        boardRevision: Int,
        transcripts: [String: AgySwarmMemberTranscript],
        overview: AgySwarmSnapshot.NarratorOverview?,
        isLive: Bool,
        now: Date
    ) -> AgySwarmSnapshot {
        let head = compiledBoard.messages.last?.seq ?? 0
        var systemAlerts: [AgySwarmSnapshot.SystemAlert] = []

        var builtMembers: [AgySwarmSnapshot.Member] = names.compactMap { name in
            guard let raw = roster.members[name] else { return nil }
            let role = effectiveRole(name: name, storedRole: raw.role)
            let tr = transcripts[name]
            let failure = isLive ? tr?.failure(at: now) : nil
            let baseStatus: AgySwarmSnapshot.MemberStatus
            if raw.isKilled {
                baseStatus = .killed
            } else if failure != nil {
                baseStatus = .error
            } else if let tr, tr.hasSteps {
                baseStatus = tr.isTurnEnded ? .waiting : .working
            } else if raw.wakeMode == "mentions" || raw.wakeMode == "anything" {
                baseStatus = .waiting
            } else {
                baseStatus = .working
            }

            let isStuck: Bool
            if isLive, baseStatus == .working, let mtime = tr?.modificationDate {
                isStuck = now.timeIntervalSince(mtime) > stuckInterval
            } else {
                isStuck = false
            }

            let counts = compiledBoard.postCounts[name] ?? (posts: 0, lastSeq: 0)
            let unread = unreadPostCount(for: name, lastReadSeq: raw.lastReadSeq, in: compiledBoard)
            let member = AgySwarmSnapshot.Member(
                name: name,
                conversationID: raw.conversationID,
                role: role,
                model: raw.model,
                workspaceMode: raw.workspaceMode,
                wakeMode: raw.wakeMode,
                status: isLive || raw.isKilled ? baseStatus : .waiting,
                isKilled: raw.isKilled,
                isStuck: isStuck,
                steps: tr?.steps ?? 0,
                posts: counts.posts,
                unread: max(0, unread),
                lastReadSeq: raw.lastReadSeq,
                lastPostSeq: counts.lastSeq,
                activity: baseStatus == .working ? tr?.activity : nil,
                failure: failure,
                channels: raw.channels ?? [])

            if isLive, !member.isKilled, !member.isRoleWorker {
                if let failure {
                    systemAlerts.append(
                        .init(
                            id: "sys-\(name)-\(failure.kind.rawValue)",
                            kind: failure.kind == .quota ? .quota : .error,
                            member: name,
                            conversationID: raw.conversationID,
                            detail: failure.detail))
                } else if isStuck {
                    systemAlerts.append(
                        .init(
                            id: "sys-\(name)-stuck",
                            kind: .stuck,
                            member: name,
                            conversationID: raw.conversationID,
                            detail: String(localized: "No transcript updates for over 10 minutes.")))
                }
            }
            return member
        }

        builtMembers.sort { lhs, rhs in
            let lhsRank = memberSortRank(lhs)
            let rhsRank = memberSortRank(rhs)
            if lhsRank != rhsRank { return lhsRank < rhsRank }
            return lhs.name.localizedStandardCompare(rhs.name) == .orderedAscending
        }

        systemAlerts.sort { lhs, rhs in
            let lhsRank = lhs.kind == .stuck ? 1 : 0
            let rhsRank = rhs.kind == .stuck ? 1 : 0
            if lhsRank != rhsRank { return lhsRank < rhsRank }
            return lhs.member.localizedStandardCompare(rhs.member) == .orderedAscending
        }

        return AgySwarmSnapshot(
            id: id, title: roster.title, head: head, members: builtMembers,
            messages: compiledBoard.messages, boardPosts: compiledBoard.boardPosts,
            knownPostSeqs: compiledBoard.knownPostSeqs, boardRevision: boardRevision,
            channels: compiledBoard.channels, systemAlerts: systemAlerts, overview: overview,
            isLive: isLive)
    }

    private static func memberSortRank(_ member: AgySwarmSnapshot.Member) -> Int {
        if member.isCoordinator { return 0 }
        switch member.status {
        case .error: return 1
        case .working: return 2
        case .waiting: return member.isRoleWorker ? 4 : 3
        case .killed: return 5
        }
    }

    private static let gregorianCalendar: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.locale = Locale(identifier: "en_US_POSIX")
        return calendar
    }()

    package static func parseBoardTimestamp(_ raw: String) -> Date? {
        guard !raw.isEmpty else { return nil }
        if let local = parseLocalBoardDateTime(raw) {
            return local
        }
        let isoCandidate = raw.replacingOccurrences(of: " ", with: "T")
        return try? Date(isoCandidate, strategy: .iso8601)
    }

    /// Fast zero-formatter parse of `yyyy-MM-dd HH:mm:ss` (the standard `board.jsonl` clock format).
    private static func parseLocalBoardDateTime(_ raw: String) -> Date? {
        let bytes = Array(raw.utf8)
        guard bytes.count == 19,
            bytes[4] == UInt8(ascii: "-"),
            bytes[7] == UInt8(ascii: "-"),
            bytes[10] == UInt8(ascii: " ") || bytes[10] == UInt8(ascii: "T"),
            bytes[13] == UInt8(ascii: ":"),
            bytes[16] == UInt8(ascii: ":")
        else { return nil }
        func digits(_ range: ClosedRange<Int>) -> Int? {
            var value = 0
            for idx in range {
                let b = bytes[idx]
                guard b >= UInt8(ascii: "0"), b <= UInt8(ascii: "9") else { return nil }
                value = value * 10 + Int(b - UInt8(ascii: "0"))
            }
            return value
        }
        guard let year = digits(0...3),
            let month = digits(5...6), (1...12).contains(month),
            let day = digits(8...9), (1...31).contains(day),
            let hour = digits(11...12), (0...23).contains(hour),
            let minute = digits(14...15), (0...59).contains(minute),
            let second = digits(17...18), (0...60).contains(second)
        else { return nil }
        var calendar = gregorianCalendar
        calendar.timeZone = .current
        return DateComponents(
            calendar: calendar, timeZone: calendar.timeZone,
            year: year, month: month, day: day, hour: hour, minute: minute, second: second
        ).date
    }

    fileprivate static func intValue(_ value: JSONValue?) -> Int? {
        switch value {
        case .number(let n)?:
            return Int(exactly: n)
        case .string(let s)?:
            return Int(s)
        default:
            return nil
        }
    }
}

// MARK: - Incremental Member Transcript Summary

/// Summarizes one Swarm member's compact `transcript.jsonl` (`steps`, whether
/// its current turn has stopped, its current tool/thinking activity, and any
/// settled error or quota failure), mirroring `swarm_board/main.mjs`.
package struct AgySwarmMemberTranscript: Sendable {
    package init() {}

    private var seenSteps: Set<Int> = []
    private var lineCount = 0
    private var highestStepIndex = -1
    private var latestPlannerCalls: [AgyStep.Call] = []
    private var resultsSinceLatestPlanner: [AgyStep.Status] = []
    private var hasSeenPlannerInCurrentTurn = false
    private var latestStepKind: AgyStep.Kind?
    private var latestStepStatus: AgyStep.Status?
    private var latestStepError: String?
    package private(set) var activity: String?
    package var modificationDate: Date?

    package var hasSteps: Bool { lineCount > 0 }

    package var steps: Int {
        max(lineCount, highestStepIndex + 1)
    }

    /// Mirrors `turnEnded` in `swarm_board/main.mjs`: a member's run has stopped
    /// when the newest step is a `PLANNER_RESPONSE` with no tool calls, or the
    /// `GENERIC` results of a tool batch containing `swarm_wait` whose own
    /// result is `DONE`.
    package var isTurnEnded: Bool {
        guard latestStepKind == .plannerResponse || latestStepKind == .toolResult else {
            return false
        }
        guard hasSeenPlannerInCurrentTurn else { return false }
        if latestPlannerCalls.isEmpty {
            return resultsSinceLatestPlanner.isEmpty && latestStepKind == .plannerResponse
        }
        guard let waitIndex = latestPlannerCalls.firstIndex(where: { $0.name == "swarm_wait" }),
            resultsSinceLatestPlanner.count >= latestPlannerCalls.count
        else { return false }
        return resultsSinceLatestPlanner[waitIndex] == .done
    }

    package mutating func apply(_ lines: [ChatLine]) {
        for line in lines {
            guard let step = AgyStep.decode(line) else { continue }
            if let index = step.stepIndex {
                if step.rewindsEarlierSteps, highestStepIndex >= 0, index <= highestStepIndex {
                    let dropped = seenSteps.filter { $0 >= index }.count
                    seenSteps = seenSteps.filter { $0 < index }
                    lineCount = max(0, lineCount - dropped)
                    highestStepIndex = index
                    hasSeenPlannerInCurrentTurn = false
                    latestPlannerCalls = []
                    resultsSinceLatestPlanner = []
                    activity = nil
                    latestStepKind = nil
                    latestStepStatus = nil
                    latestStepError = nil
                }
                guard seenSteps.insert(index).inserted else { continue }
                highestStepIndex = max(highestStepIndex, index)
            }
            lineCount += 1
            latestStepKind = step.kind
            latestStepStatus = step.status
            latestStepError = step.error

            switch step.kind {
            case .userInput:
                hasSeenPlannerInCurrentTurn = false
                latestPlannerCalls = []
                resultsSinceLatestPlanner = []
                activity = nil
            case .plannerResponse:
                hasSeenPlannerInCurrentTurn = true
                latestPlannerCalls = step.calls
                resultsSinceLatestPlanner = []
                if step.calls.contains(where: { $0.name == "swarm_wait" }) {
                    activity = nil
                } else if let toolLabel = step.calls.compactMap(Self.describeToolCall).last {
                    activity = toolLabel
                } else if let heading = Self.thinkingHeading(in: step.thinking) {
                    activity = heading
                } else if step.calls.isEmpty {
                    activity = nil
                }
            case .toolResult:
                resultsSinceLatestPlanner.append(step.status)
                if isTurnEnded {
                    activity = nil
                }
            case .systemMessage:
                if isTurnEnded {
                    hasSeenPlannerInCurrentTurn = false
                    latestPlannerCalls = []
                    resultsSinceLatestPlanner = []
                    activity = nil
                }
            case .errorMessage, .checkpoint, .ephemeral, .unknown:
                break
            }
        }
    }

    package func failure(at now: Date) -> AgySwarmSnapshot.Failure? {
        guard let latestStepKind else { return nil }
        let isModelError = latestStepKind == .errorMessage
        let isSettledToolError: Bool
        if latestStepStatus == .error, let mtime = modificationDate {
            isSettledToolError = now.timeIntervalSince(mtime) >= AgySwarmParser.stepErrorSettleInterval
        } else {
            isSettledToolError = false
        }
        guard isModelError || isSettledToolError else { return nil }
        let rawText = (latestStepError ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let detail = rawText.isEmpty ? (isModelError ? "Model error" : "Step failed") : Self.oneLine(rawText, maxLength: 180)
        let isQuota = detail.range(
            of: #"RESOURCE_EXHAUSTED|quota|\b429\b|exhausted your capacity|rate.?limit"#,
            options: [.regularExpression, .caseInsensitive]) != nil
        return AgySwarmSnapshot.Failure(kind: isQuota ? .quota : .error, detail: detail)
    }

    private static func describeToolCall(_ call: AgyStep.Call) -> String? {
        switch call.name {
        case "": return nil
        case "swarm_wait": return String(localized: "Waiting for posts")
        case "read_board": return String(localized: "Reading the board")
        case "post_message": return String(localized: "Posting to the board")
        default: break
        }
        if let summary = stringArg("toolSummary", in: call.args) ?? stringArg("toolAction", in: call.args),
            !summary.isEmpty
        {
            return oneLine(summary)
        }
        if let path = stringArg("Path", in: call.args)
            ?? stringArg("AbsolutePath", in: call.args)
            ?? stringArg("TargetFile", in: call.args),
            !path.isEmpty
        {
            let base = URL(fileURLWithPath: path).lastPathComponent
            switch call.name {
            case "read_file", "view_file": return "Read \(base)"
            case "write_file", "write_to_file": return "Write \(base)"
            case "edit_file", "replace_file_content", "multi_replace_file_content": return "Edit \(base)"
            default: break
            }
        }
        if (call.name == "grep_search" || call.name == "codebase_search" || call.name == "code_search"),
            let query = stringArg("Query", in: call.args), !query.isEmpty
        {
            return oneLine("Search \(query)")
        }
        if call.name == "swarm", let action = stringArg("action", in: call.args) {
            let target = stringArg("name", in: call.args) ?? ""
            return oneLine("swarm \(action) \(target)")
        }
        return call.name
    }

    /// Reads an argument from either `transcript_full.jsonl` (decoded JSON string)
    /// or `transcript.jsonl` (JSON-quoted string value).
    private static func stringArg(_ key: String, in args: JSONValue?) -> String? {
        guard let raw = args?[key]?.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines),
            !raw.isEmpty
        else { return nil }
        if raw.count >= 2, raw.first == "\"", raw.last == "\"",
            let data = raw.data(using: .utf8),
            let decoded = try? JSONDecoder().decode(String.self, from: data)
        {
            return decoded
        }
        return raw
    }

    private static func thinkingHeading(in thinking: String?) -> String? {
        guard let thinking, !thinking.isEmpty else { return nil }
        var latest: String?
        for rawLine in thinking.split(separator: "\n") {
            let trimmed = rawLine.trimmingCharacters(in: .whitespaces)
            if trimmed.count >= 7, trimmed.hasPrefix("**"), trimmed.hasSuffix("**") {
                let inner = trimmed.dropFirst(2).dropLast(2).trimmingCharacters(in: .whitespaces)
                if !inner.isEmpty, !inner.contains("*") {
                    latest = oneLine(String(inner))
                }
            }
        }
        return latest
    }

    private static func oneLine(_ text: String, maxLength: Int = 96) -> String {
        let cleaned = text
            .replacingOccurrences(of: "`", with: "")
            .replacingOccurrences(of: "**", with: "")
            .split(whereSeparator: \.isWhitespace)
            .joined(separator: " ")
        guard cleaned.count > maxLength else { return cleaned }
        return String(cleaned.prefix(maxLength - 1)).trimmingCharacters(in: .whitespaces) + "…"
    }
}
