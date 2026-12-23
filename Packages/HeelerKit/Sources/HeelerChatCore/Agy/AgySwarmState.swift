import Foundation
import HeelerCore

package struct AgySwarmState: Equatable, Sendable {
    package var id: String
    package var rounds: [AgySwarmRound]
    package var members: [AgySwarmMember]
    package var channels: [AgySwarmSnapshot.Channel]
    package var posts: [AgySwarmPost]
    package var reading: AgySwarmEvidence.Reading
    package var agent: AgySwarmAgentActivity
    package var holdsActivePace: Bool

    package init(
        id: String, rounds: [AgySwarmRound] = [], members: [AgySwarmMember] = [],
        channels: [AgySwarmSnapshot.Channel] = [], posts: [AgySwarmPost] = [],
        reading: AgySwarmEvidence.Reading = .waiting, agent: AgySwarmAgentActivity = .none,
        holdsActivePace: Bool = false
    ) {
        self.id = id
        self.rounds = rounds
        self.members = members
        self.channels = channels
        self.posts = posts
        self.reading = reading
        self.agent = agent
        self.holdsActivePace = holdsActivePace
    }
}

package enum AgySwarmAgentActivity: Equatable, Sendable {
    case none
    case waiting
    case working(String?)
}

package struct AgySwarmRound: Identifiable, Equatable, Sendable {
    package enum Notice: Equatable, Sendable {
        case limit(resetsAt: Date?)
        case restarted
        case idle(since: Date)
    }

    package struct Section: Identifiable, Equatable, Sendable {
        package enum Title: Equatable, Sendable {
            case thread(String)
            case other
        }

        package var title: Title?
        package var taskIDs: [Int]

        package init(title: Title?, taskIDs: [Int]) {
            self.title = title
            self.taskIDs = taskIDs
        }

        package var id: Int { taskIDs.first ?? 0 }
    }

    package var id: Int
    package var title: String
    package var startedAt: Date?
    package var endedAt: Date?
    package var isFinished: Bool
    package var isWrappingUp: Bool
    package var conclusion: String?
    package var tasks: [AgySwarmTask]
    package var sections: [Section]
    package var narrator: String?
    package var narration: String?
    package var notice: Notice?

    package init(
        id: Int, title: String, startedAt: Date?, endedAt: Date? = nil, isFinished: Bool = false,
        isWrappingUp: Bool = false, conclusion: String? = nil, tasks: [AgySwarmTask], sections: [Section] = [],
        narrator: String? = nil, narration: String? = nil, notice: Notice? = nil
    ) {
        self.id = id
        self.title = title
        self.startedAt = startedAt
        self.endedAt = endedAt
        self.isFinished = isFinished
        self.isWrappingUp = isWrappingUp
        self.conclusion = conclusion
        self.tasks = tasks
        self.sections = sections
        self.narrator = narrator
        self.narration = narration
        self.notice = notice
    }

    package var total: Int { tasks.count { $0.state != .stopped } }
    package var done: Int { tasks.count { $0.state == .done } }
    package var stopped: Int { tasks.count { $0.state == .stopped } }
    package var unreported: Int { tasks.count { $0.state == .noReport } }
    package var latestReport: Int? { tasks.compactMap(\.report).max() }

    package func task(_ id: Int) -> AgySwarmTask? { tasks.first { $0.id == id } }
}

package struct AgySwarmTask: Identifiable, Equatable, Sendable {
    package var id: Int
    package var member: String
    package var helps: String?
    package var title: String
    package var state: AgySwarmTaskState
    package var preview: String?
    package var report: Int?
    package var earlierReports: [Int]
    package var startedAt: Date?
    package var finishedAt: Date?
    package var changedAt: Date?

    package init(
        id: Int, member: String, helps: String? = nil, title: String, state: AgySwarmTaskState, preview: String? = nil,
        report: Int? = nil, earlierReports: [Int] = [], startedAt: Date? = nil, finishedAt: Date? = nil,
        changedAt: Date? = nil
    ) {
        self.id = id
        self.member = member
        self.helps = helps
        self.title = title
        self.state = state
        self.preview = preview
        self.report = report
        self.earlierReports = earlierReports
        self.startedAt = startedAt
        self.finishedAt = finishedAt
        self.changedAt = changedAt
    }

    package var openingSeq: Int { id % AgySwarmRoundFolder.sharedPostStride }

    package var wasGiven: Bool { id < AgySwarmRoundFolder.wokenOffset * AgySwarmRoundFolder.sharedPostStride }

    package var brief: Int? {
        id < AgySwarmRoundFolder.unassignedOffset * AgySwarmRoundFolder.sharedPostStride ? openingSeq : nil
    }
}

package enum AgySwarmTaskState: Equatable, Sendable {
    package enum Wait: Equatable, Sendable {
        case nobody
        case agent
        case member(String)
        case members(Int)
    }

    package enum Trouble: Equatable, Sendable {
        case limit(resetsAt: Date?)
        case model
        case stuck(since: Date)
    }

    case working(activity: String?, longRunningSince: Date?)
    case waiting(Wait)
    case notStarted
    case done
    case stopped
    case noReport
    case halted
    case trouble(Trouble, detail: String?)

    package var isSettled: Bool {
        switch self {
        case .done, .stopped, .noReport: true
        case .working, .waiting, .notStarted, .halted, .trouble: false
        }
    }
}

package struct AgySwarmPost: Identifiable, Equatable, Sendable {
    package enum Kind: Equatable, Sendable {
        case brief
        case report
        case stall
        case message
    }

    package var seq: Int
    package var author: String
    package var isAgent: Bool
    package var kind: Kind
    package var text: String
    package var body: String
    package var preview: String
    package var report: String?
    package var date: Date?
    package var channel: String
    package var recipients: [String]
    package var addressesAll: Bool
    package var mentions: Set<String>
    package var mentionsAll: Bool
    package var citations: [Int]
    package var roundID: Int?

    package init(
        seq: Int, author: String, isAgent: Bool, kind: Kind, text: String, body: String, preview: String,
        report: String? = nil, date: Date?, channel: String, recipients: [String] = [], addressesAll: Bool = false,
        mentions: Set<String> = [], mentionsAll: Bool = false, citations: [Int] = [], roundID: Int? = nil
    ) {
        self.seq = seq
        self.author = author
        self.isAgent = isAgent
        self.kind = kind
        self.text = text
        self.body = body
        self.preview = preview
        self.report = report
        self.date = date
        self.channel = channel
        self.recipients = recipients
        self.addressesAll = addressesAll
        self.mentions = mentions
        self.mentionsAll = mentionsAll
        self.citations = citations
        self.roundID = roundID
    }

    package var id: Int { seq }
}

package struct AgySwarmMember: Identifiable, Equatable, Sendable {
    package enum Role: Equatable, Sendable {
        case worker
        case monitor
        case narrator
    }

    package var name: String
    package var conversationID: String
    package var role: Role
    package var state: AgySwarmTaskState
    package var model: String?
    package var effort: String?
    package var differsFromAgent: Bool
    package var hasOwnCopy: Bool
    package var isFork: Bool
    package var isKilled: Bool

    package init(
        name: String, conversationID: String, role: Role, state: AgySwarmTaskState, model: String? = nil,
        effort: String? = nil, differsFromAgent: Bool = false, hasOwnCopy: Bool = false, isFork: Bool = false,
        isKilled: Bool = false
    ) {
        self.name = name
        self.conversationID = conversationID
        self.role = role
        self.state = state
        self.model = model
        self.effort = effort
        self.differsFromAgent = differsFromAgent
        self.hasOwnCopy = hasOwnCopy
        self.isFork = isFork
        self.isKilled = isKilled
    }

    package var id: String { name }
    package var takesMessages: Bool { role == .worker }
}
