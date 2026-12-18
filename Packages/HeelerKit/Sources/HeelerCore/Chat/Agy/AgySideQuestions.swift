import Foundation

/// Live snapshot of active Antigravity CLI `/btw` side-question threads
/// referenced by `<configRoot>/annotations/<parent-uuid>.pbtxt`.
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

        package init(
            id: String,
            title: String,
            status: Status,
            previewText: String? = nil,
            lastActivityAt: Date? = nil
        ) {
            self.id = id
            self.title = title
            self.status = status
            self.previewText = previewText
            self.lastActivityAt = lastActivityAt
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
