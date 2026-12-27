import Foundation

package struct ChatSwarmApprovalFacts: Equatable, Sendable {
    package enum Subject: Equatable, Sendable {
        case command
        case editFile
        case createFile
        case other
    }

    package struct Waiting: Equatable, Sendable {
        package var member: String
        package var subject: Subject

        package init(member: String, subject: Subject) {
            self.member = member
            self.subject = subject
        }
    }

    package struct Unanswered: Equatable, Sendable {
        package var member: String
        package var subject: Subject
        package var target: String
        package var step: Int

        package init(member: String, subject: Subject, target: String, step: Int) {
            self.member = member
            self.subject = subject
            self.target = target
            self.step = step
        }
    }

    package var waiting: [Waiting]
    package var isShownAsCard: Bool
    package var sendingTo: String?
    package var unanswered: [Unanswered]

    package init(
        waiting: [Waiting] = [], isShownAsCard: Bool = false, sendingTo: String? = nil, unanswered: [Unanswered] = []
    ) {
        self.waiting = waiting
        self.isShownAsCard = isShownAsCard
        self.sendingTo = sendingTo
        self.unanswered = unanswered
    }

    package var isAsking: Bool { !waiting.isEmpty || sendingTo != nil }

    package func requestedSubject(by member: String) -> Subject? {
        waiting.first { $0.member == member }?.subject
    }

    package func unansweredRequest(from member: String) -> Unanswered? {
        unanswered.first { $0.member == member }
    }
}
