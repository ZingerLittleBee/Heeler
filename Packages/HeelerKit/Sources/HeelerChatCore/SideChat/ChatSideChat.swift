import Foundation
import HeelerCore

package struct ChatSideQuestionObservation: Equatable, Sendable {
    package enum Phase: Equatable, Sendable {
        case answering
        case answered(String)
        case cancelled
        case failed(String)
        case ended
    }

    package var id: String
    package var question: String?
    package var phase: Phase
    package var finishedAt: Date?

    package init(id: String, question: String?, phase: Phase, finishedAt: Date? = nil) {
        self.id = id
        self.question = question
        self.phase = phase
        self.finishedAt = finishedAt
    }

    package static func agy(_ snapshot: AgySideQuestionSnapshot) -> [ChatSideQuestionObservation] {
        snapshot.items.map { item in
            let phase: Phase
            switch item.status {
            case .working:
                phase = .answering
            case .idle:
                if let answer = item.answer {
                    phase = .answered(answer)
                } else if let failure = item.failure {
                    phase = .failed(failure)
                } else {
                    phase = .ended
                }
            }
            return ChatSideQuestionObservation(
                id: item.id, question: item.question, phase: phase, finishedAt: item.lastActivityAt)
        }
    }
}

package struct ChatSideQuestionPoll: Equatable, Sendable {
    package var observations: [ChatSideQuestionObservation]
    package var isLive: Bool
    package var agySnapshot: AgySideQuestionSnapshot?

    package init(
        observations: [ChatSideQuestionObservation] = [],
        isLive: Bool = true,
        agySnapshot: AgySideQuestionSnapshot? = nil
    ) {
        self.observations = observations
        self.isLive = isLive
        self.agySnapshot = agySnapshot
    }

    package var hasWorking: Bool {
        observations.contains { $0.phase == .answering }
    }

    package var holdsActivePace: Bool {
        isLive && hasWorking
    }
}

package struct ChatSideChat: Equatable, Sendable {
    package enum Origin: Equatable, Sendable {
        case chat
        case terminal
    }

    package enum State: Equatable, Sendable {
        case asking
        case answering
        case answered(String)
        case cancelled
        case failed(String)
        case unconfirmed

        package var isActive: Bool {
            switch self {
            case .asking, .answering: true
            case .answered, .cancelled, .failed, .unconfirmed: false
            }
        }
    }

    package struct Entry: Identifiable, Equatable, Sendable {
        package let id: UUID
        package var question: String
        package var origin: Origin
        package var state: State
        package var askedAt: Date
        package var answeredAt: Date?
        package var sourceID: String?
        package var messageID: UUID?
        package var isUnread = false
        var askEpoch = 0

        package init(
            id: UUID, question: String, origin: Origin, state: State, askedAt: Date,
            answeredAt: Date? = nil, sourceID: String? = nil, messageID: UUID? = nil, isUnread: Bool = false
        ) {
            self.id = id
            self.question = question
            self.origin = origin
            self.state = state
            self.askedAt = askedAt
            self.answeredAt = answeredAt
            self.sourceID = sourceID
            self.messageID = messageID
            self.isUnread = isUnread
        }

        package var answer: String? {
            if case .answered(let text) = state { return text }
            return nil
        }

        var awaitsSource: Bool {
            sourceID == nil && origin == .chat && (state.isActive || state == .unconfirmed)
        }

        package var answerDuration: TimeInterval? {
            guard let answeredAt, answer != nil, origin == .chat else { return nil }
            return max(0, answeredAt.timeIntervalSince(askedAt))
        }
    }

    package static let unconfirmedAfter: TimeInterval = 60

    package private(set) var entries: [Entry] = []
    private var forgottenSourceIDs: Set<String> = []
    private var forgottenQuestions: [ForgottenQuestion] = []
    private var askEpoch = 0
    private var firstSeenEpochs: [String: Int] = [:]

    package init() {}

    package var activeEntry: Entry? {
        entries.last { $0.state.isActive }
    }

    package var isAnswering: Bool { activeEntry != nil }

    package var awaitingConfirmation: Entry? {
        entries.last { $0.awaitsSource && $0.state == .answering }
    }

    package var unreadCount: Int {
        entries.count { $0.isUnread }
    }

    package var lastAnswer: String? {
        entries.last { $0.answer != nil }?.answer
    }

    package var isEmpty: Bool { entries.isEmpty }

    package func entry(_ id: Entry.ID) -> Entry? {
        entries.first { $0.id == id }
    }

    @discardableResult
    package mutating func ask(_ question: String, id: UUID = UUID(), at date: Date) -> Entry {
        askEpoch += 1
        var entry = Entry(id: id, question: question, origin: .chat, state: .asking, askedAt: date)
        entry.askEpoch = askEpoch
        entries.append(entry)
        return entry
    }

    package mutating func sent(_ id: Entry.ID, messageID: UUID?) {
        guard let index = entries.firstIndex(where: { $0.id == id }) else { return }
        entries[index].messageID = messageID
        if entries[index].state == .asking {
            entries[index].state = .answering
        }
    }

    package mutating func withdraw(_ id: Entry.ID) {
        entries.removeAll { $0.id == id }
    }

    package mutating func fail(_ id: Entry.ID, reason: String) {
        guard let index = entries.firstIndex(where: { $0.id == id }), entries[index].state.isActive,
            entries[index].sourceID == nil
        else { return }
        entries[index].state = .failed(reason)
    }

    package mutating func markUnconfirmed(_ id: Entry.ID) {
        guard let index = entries.firstIndex(where: { $0.id == id }), entries[index].state.isActive,
            entries[index].sourceID == nil
        else { return }
        entries[index].state = .unconfirmed
    }

    package mutating func cancel(_ id: Entry.ID) {
        guard let index = entries.firstIndex(where: { $0.id == id }), entries[index].state.isActive else { return }
        if entries[index].awaitsSource { forgottenQuestions.append(.init(entries[index])) }
        entries[index].state = .cancelled
        if let source = entries[index].sourceID { forgottenSourceIDs.insert(source) }
    }

    package mutating func markRead() {
        for index in entries.indices where entries[index].isUnread {
            entries[index].isUnread = false
        }
    }

    package mutating func clear(_ ids: Set<Entry.ID>) {
        for entry in entries where ids.contains(entry.id) {
            if let source = entry.sourceID { forgottenSourceIDs.insert(source) }
            if entry.awaitsSource { forgottenQuestions.append(.init(entry)) }
        }
        entries.removeAll { ids.contains($0.id) }
    }

    package mutating func observe(
        _ observations: [ChatSideQuestionObservation], at date: Date, markUnread: Bool = true
    ) {
        for observation in observations where firstSeenEpochs[observation.id] == nil {
            firstSeenEpochs[observation.id] = askEpoch
        }
        let byID = Dictionary(observations.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        var claimed = Set(entries.compactMap(\.sourceID))
        for index in entries.indices {
            guard let source = entries[index].sourceID, !forgottenSourceIDs.contains(source) else { continue }
            if let observation = byID[source] {
                apply(observation, to: index, at: date, markUnread: markUnread)
            } else if entries[index].state.isActive {
                entries[index].state = .cancelled
            }
        }
        for index in entries.indices.reversed() where entries[index].awaitsSource {
            guard
                let observation = observations.last(where: { observation in
                    !claimed.contains(observation.id) && !forgottenSourceIDs.contains(observation.id)
                        && firstSeenEpochs[observation.id, default: 0] >= entries[index].askEpoch
                        && observation.question.map { ChatSideQuestionRules.matches(entries[index].question, $0) }
                            == true
                })
            else { continue }
            claimed.insert(observation.id)
            entries[index].sourceID = observation.id
            apply(observation, to: index, at: date, markUnread: markUnread)
        }
        for observation in observations
        where !claimed.contains(observation.id) && !forgottenSourceIDs.contains(observation.id) {
            guard let question = observation.question else { continue }
            if let forgotten = forgottenQuestions.firstIndex(where: { forgotten in
                firstSeenEpochs[observation.id, default: 0] >= forgotten.askEpoch
                    && ChatSideQuestionRules.matches(forgotten.question, question)
            }) {
                forgottenQuestions.remove(at: forgotten)
                forgottenSourceIDs.insert(observation.id)
                continue
            }
            if entries.contains(where: { entry in
                entry.awaitsSource && firstSeenEpochs[observation.id, default: 0] >= entry.askEpoch
                    && ChatSideQuestionRules.matches(entry.question, question)
            }) {
                continue
            }
            claimed.insert(observation.id)
            entries.append(
                Entry(
                    id: UUID(), question: question, origin: .terminal, state: .answering, askedAt: date,
                    sourceID: observation.id))
            apply(observation, to: entries.count - 1, at: date, markUnread: false)
        }
        let recordedEntries = entries.filter { $0.origin == .chat && $0.sourceID != nil }
        let unread = observations.filter { observation in
            observation.question == nil && !claimed.contains(observation.id)
                && !forgottenSourceIDs.contains(observation.id)
        }
        forgottenQuestions.removeAll { forgotten in
            let overtaken = recordedEntries.contains { entry in
                entry.askEpoch > forgotten.askEpoch
                    && ChatSideQuestionRules.matches(entry.question, forgotten.question)
            }
            return overtaken
                && !unread.contains { firstSeenEpochs[$0.id, default: 0] >= forgotten.askEpoch }
        }
    }

    private struct ForgottenQuestion: Equatable, Sendable {
        var question: String
        var askEpoch: Int

        init(_ entry: Entry) {
            question = entry.question
            askEpoch = entry.askEpoch
        }
    }

    package mutating func expireUnmatched(at date: Date, after interval: TimeInterval = unconfirmedAfter) {
        for index in entries.indices
        where entries[index].sourceID == nil && entries[index].state == .answering
            && date.timeIntervalSince(entries[index].askedAt) >= interval
        {
            entries[index].state = .unconfirmed
        }
    }

    private mutating func apply(
        _ observation: ChatSideQuestionObservation, to index: Int, at date: Date, markUnread: Bool
    ) {
        switch observation.phase {
        case .answering:
            switch entries[index].state {
            case .asking, .answering, .unconfirmed:
                entries[index].state = .answering
            case .answered, .cancelled, .failed:
                break
            }
        case .answered(let text):
            if entries[index].answer != text {
                let wasAnswered = entries[index].answer != nil
                entries[index].state = .answered(text)
                if !wasAnswered {
                    entries[index].answeredAt = observation.finishedAt.map { max($0, entries[index].askedAt) } ?? date
                    if markUnread, entries[index].origin == .chat { entries[index].isUnread = true }
                }
            }
        case .cancelled:
            if entries[index].state.isActive || entries[index].state == .unconfirmed {
                entries[index].state = .cancelled
            }
        case .failed(let reason):
            if entries[index].state.isActive || entries[index].state == .unconfirmed {
                entries[index].state = .failed(reason)
            }
        case .ended:
            if entries[index].state.isActive {
                entries[index].state = .unconfirmed
            }
        }
    }
}
