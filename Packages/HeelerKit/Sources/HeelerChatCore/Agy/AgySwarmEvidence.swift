import Foundation
import HeelerCore

package struct AgySwarmEvidence: Equatable, Sendable {
    package struct Member: Equatable, Sendable {
        package var name: String
        package var conversationID: String
        package var role: String
        package var model: String
        package var workspaceMode: String
        package var isKilled: Bool

        package init(
            name: String, conversationID: String, role: String, model: String, workspaceMode: String, isKilled: Bool
        ) {
            self.name = name
            self.conversationID = conversationID
            self.role = role
            self.model = model
            self.workspaceMode = workspaceMode
            self.isKilled = isKilled
        }

        package var isCoordinator: Bool { role == "coordinator" || name == "coordinator" }
    }

    package struct Post: Equatable, Sendable {
        package var seq: Int
        package var author: String
        package var text: String
        package var date: Date?
        package var channel: String
        package var isBrief: Bool
        package var tokens: AgySwarmParser.ExtractedBoardTokens

        package init(
            seq: Int, author: String, text: String, date: Date?, channel: String, isBrief: Bool,
            tokens: AgySwarmParser.ExtractedBoardTokens
        ) {
            self.seq = seq
            self.author = author
            self.text = text
            self.date = date
            self.channel = channel
            self.isBrief = isBrief
            self.tokens = tokens
        }
    }

    package enum Reading: Equatable, Sendable {
        case waiting
        case current
        case failed(lastReadAt: Date?)
    }

    package var swarmID: String
    package var members: [Member]
    package var channels: [AgySwarmSnapshot.Channel]
    package var posts: [Post]
    package var structureRevision: Int
    package var coordinator: AgySwarmCoordinatorDigest
    package var digests: [String: AgySwarmMemberDigest]
    package var reading: Reading
    package var isCaughtUp: Bool
    package var clockSkew: TimeInterval
    package var seenAt: Date?

    package init(
        swarmID: String, members: [Member] = [], channels: [AgySwarmSnapshot.Channel] = [], posts: [Post] = [],
        structureRevision: Int = 0, coordinator: AgySwarmCoordinatorDigest = AgySwarmCoordinatorDigest(),
        digests: [String: AgySwarmMemberDigest] = [:], reading: Reading = .waiting, isCaughtUp: Bool = false,
        clockSkew: TimeInterval = 0, seenAt: Date? = nil
    ) {
        self.swarmID = swarmID
        self.members = members
        self.channels = channels
        self.posts = posts
        self.structureRevision = structureRevision
        self.coordinator = coordinator
        self.digests = digests
        self.reading = reading
        self.isCaughtUp = isCaughtUp
        self.clockSkew = clockSkew
        self.seenAt = seenAt
    }
}

package struct AgySwarmMemberDigest: Equatable, Sendable {
    package struct Command: Equatable, Sendable {
        package var id: String
        package var label: String
        package var startedAt: Date?

        package init(id: String, label: String, startedAt: Date?) {
            self.id = id
            self.label = label
            self.startedAt = startedAt
        }
    }

    package struct Failure: Equatable, Sendable {
        package enum Kind: Equatable, Sendable {
            case limit
            case model
        }

        package var kind: Kind
        package var firstAt: Date?
        package var detail: String
        package var resetsAt: Date?

        package init(kind: Kind, firstAt: Date?, detail: String, resetsAt: Date? = nil) {
            self.kind = kind
            self.firstAt = firstAt
            self.detail = detail
            self.resetsAt = resetsAt
        }
    }

    package struct Kill: Equatable, Sendable {
        package var member: String
        package var date: Date?

        package init(member: String, date: Date?) {
            self.member = member
            self.date = date
        }
    }

    package var isCaughtUp = false
    package var hasSteps = false
    package var hasWorked = false
    package var lastStepAt: Date?
    package var lastWorkAt: Date?
    package var activity: String?
    package var pausedSince: Date?
    package var openCommands: [Command] = []
    package var failure: Failure?
    package var kills: [Kill] = []
    package var model: String?

    package init() {}
}

package struct AgySwarmCoordinatorDigest: Equatable, Sendable {
    package struct UserMessage: Equatable, Sendable {
        package var step: Int
        package var date: Date?
        package var text: String

        package init(step: Int, date: Date?, text: String) {
            self.step = step
            self.date = date
            self.text = text
        }
    }

    package struct Plan: Equatable, Sendable {
        package struct Thread: Equatable, Sendable {
            package var title: String
            package var members: [String]

            package init(title: String, members: [String]) {
                self.title = title
                self.members = members
            }
        }

        package var step: Int
        package var date: Date?
        package var goalTitle: String?
        package var titles: [String: String]
        package var threads: [Thread]

        package init(step: Int, date: Date?, goalTitle: String?, titles: [String: String], threads: [Thread]) {
            self.step = step
            self.date = date
            self.goalTitle = goalTitle
            self.titles = titles
            self.threads = threads
        }
    }

    package struct Addition: Equatable, Sendable {
        package var step: Int
        package var date: Date?
        package var member: String
        package var isFork: Bool

        package init(step: Int, date: Date?, member: String, isFork: Bool) {
            self.step = step
            self.date = date
            self.member = member
            self.isFork = isFork
        }
    }

    package struct Reply: Equatable, Sendable {
        package var step: Int
        package var date: Date?
        package var text: String

        package init(step: Int, date: Date?, text: String) {
            self.step = step
            self.date = date
            self.text = text
        }
    }

    package var userMessages: [UserMessage] = []
    package var plans: [Plan] = []
    package var additions: [Addition] = []
    package var replies: [Reply] = []
    package var restarts: [Date] = []
    package var own = AgySwarmMemberDigest()

    package init() {}
}

package enum AgySwarmAgentStatus: Equatable, Sendable {
    case working
    case blocked
    case idle
    case gone
}
