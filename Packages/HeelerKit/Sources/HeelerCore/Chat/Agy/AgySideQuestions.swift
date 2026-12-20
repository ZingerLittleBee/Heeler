import Foundation

package struct AgySideQuestionSnapshot: Equatable, Sendable {
    package enum Status: String, Equatable, Sendable {
        case working
        case idle
    }

    package struct Item: Identifiable, Equatable, Sendable {
        package let id: String
        package var title: String
        package var status: Status
        package var previewText: String?
        package var lastActivityAt: Date?
        package var question: String?
        package var answer: String?
        package var failure: String?

        package init(
            id: String,
            title: String,
            status: Status,
            previewText: String? = nil,
            lastActivityAt: Date? = nil,
            question: String? = nil,
            answer: String? = nil,
            failure: String? = nil
        ) {
            self.id = id
            self.title = title
            self.status = status
            self.previewText = previewText
            self.lastActivityAt = lastActivityAt
            self.question = question
            self.answer = answer
            self.failure = failure
        }
    }

    package var items: [Item]
    package var isLive: Bool

    package init(items: [Item], isLive: Bool) {
        self.items = items
        self.isLive = isLive
    }

    package var hasWorking: Bool {
        items.contains { $0.status == .working }
    }

    package var activeCount: Int {
        items.count { $0.status == .working }
    }

    package var holdsActivePace: Bool {
        isLive && hasWorking
    }
}
